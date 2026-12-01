// The sanitize layer (docs/design/connectors.md, 3.8): one pure function from a plugin's raw line to a
// typed event or a refusal. After `accept` only integers, enums and a host-issued post ref survive; no
// string a plugin sent is kept, and a `Reject` holds none, so nothing can be echoed back.
//
// The parse is its own strict scanner (StrictJSON), not Foundation's JSON reader: a repeated key, a leading
// zero, a lone surrogate or lossy UTF-8 must be refused, and that reader cannot say so. The wire
// is ASCII only, so any backslash is refused and no escape is ever decoded.
//
// Order (each step runs across every field before the next, so the reason is deterministic):
//   0 token shape on the raw bytes   1 size and byte set   2 parse, "jsonrpc", top-level keys
//   3 request / response             4 notification method  5 envelope, catalogue, grant
//   6 data key set                   7 integers             8 enums and refs
//   10 seq above the last            11 rate bucket
// Step 9 (a string outside an enum slot) is the JSON-type pass at the start of step 7.
// Nothing here touches the clock, a file, a process or the network: the host stamps arrival time into
// SeqState.nowMs before each call.

import Foundation

// MARK: - Grants

/// What one connector may send and be sent: the manifest intersected with the user's grants (offered
/// in the initialize request), then narrowed to what the plugin declared (effective). Until it is
/// narrowed, nothing is granted.
struct Grants: Equatable {
    let connectorId: String
    let offeredEmits: [EventType]
    let offeredAccepts: [EventType]
    let emits: Set<EventType>
    let accepts: Set<EventType>
    let eventsPerMinute: Int
    let burst: Int
    let maxLineBytes: Int

    /// From the manifest's and the grant file's raw `type@v` strings; unknown names are dropped, and the
    /// result is in catalogue order. Both limits are clamped to 1...the wire's own maximum.
    static func offer(connectorId: String, manifestEmits: [String], manifestAccepts: [String], grantedEmits: [String], grantedAccepts: [String],
                      eventsPerMinute: Int, maxLineBytes: Int) -> Grants {
        func both(_ a: [String], _ b: [String], inbound: Bool) -> [EventType] {
            EventType.allCases.filter { $0.inbound == inbound && a.contains($0.rawValue) && b.contains($0.rawValue) }
        }
        return Grants(connectorId: connectorId,
                      offeredEmits: both(manifestEmits, grantedEmits, inbound: true), offeredAccepts: both(manifestAccepts, grantedAccepts, inbound: false),
                      emits: [], accepts: [],
                      eventsPerMinute: max(1, min(eventsPerMinute, ConnectorWire.eventsPerMinute)), burst: ConnectorWire.burst,
                      maxLineBytes: max(1, min(maxLineBytes, ConnectorWire.maxLineBytes)))
    }

    /// The effective sets: what the plugin declared, intersected with what was offered.
    func narrowed(emits declared: [EventType], accepts declaredAccepts: [EventType]) -> Grants {
        Grants(connectorId: connectorId, offeredEmits: offeredEmits, offeredAccepts: offeredAccepts,
               emits: Set(offeredEmits).intersection(declared), accepts: Set(offeredAccepts).intersection(declaredAccepts),
               eventsPerMinute: eventsPerMinute, burst: burst, maxLineBytes: maxLineBytes)
    }
}

// MARK: - Typed results

enum DomainEvent: Equatable {
    case status(ConnectorState, retryAfterS: Int)
    case presence(PresenceKind, untilMin: Int)
    case inbox(letters: Int, mentions: Int)
    case postResult(ref: PostRef, outcome: PostOutcome)
}

enum RpcReply: Equatable {
    case initialize(protocol: Int, version: ConnectorVersion, emits: [EventType], accepts: [EventType])
    case unsupportedProtocol(supported: [Int], requested: Int)
    case pong
    case shutdownDone
}

enum ConnectorEvent: Equatable {
    case event(seq: UInt32, DomainEvent)
    case initialized
    case response(id: Int, RpcReply)
}

/// A request the host sent and is waiting on.
enum IssuedRequest: Equatable { case initialize, ping, shutdown }

/// An accepted line: the typed event, and the state the host uses for the next line.
struct Accepted: Equatable {
    let event: ConnectorEvent
    let next: SeqState
}

/// A refusal. It holds no string, so no plugin text can leave through it.
enum Reject: Error, Equatable {
    case dropped(RejectReason, seq: UInt32?)
    case methodNotFound(id: Int?)
    case unknownResponse
    /// A token-shaped line parks the plugin; nothing else does.
    var parks: Bool { self == .dropped(.tokenShape, seq: nil) }
}

// MARK: - Sequence and rate state

/// Integer token bucket: one token is 60000 units, a millisecond adds `perMinute` units.
struct RateBucket: Equatable {
    static let tokenUnits = 60000
    var units: Int
    var stampMs: Int64

    static func full(burst: Int, atMs: Int64) -> RateBucket { RateBucket(units: burst * tokenUnits, stampMs: atMs) }

    func refilled(nowMs: Int64, perMinute: Int, burst: Int) -> RateBucket {
        let capacity = burst * Self.tokenUnits
        let elapsed = min(max(0, nowMs - stampMs), Int64(capacity))
        return RateBucket(units: min(capacity, units + Int(elapsed) * perMinute), stampMs: nowMs)
    }
}

/// What the host knows about the line so far. `nowMs` is the host's arrival stamp for the line being checked.
struct SeqState: Equatable {
    var lastSeq: UInt32?
    var issued: [Int: IssuedRequest]
    var issuedRefs: Set<UInt32>
    var bucket: RateBucket
    var nowMs: Int64

    init(nowMs: Int64, lastSeq: UInt32? = nil, issued: [Int: IssuedRequest] = [:], issuedRefs: Set<UInt32> = [], bucket: RateBucket? = nil) {
        self.lastSeq = lastSeq
        self.issued = issued
        self.issuedRefs = issuedRefs
        self.bucket = bucket ?? RateBucket.full(burst: ConnectorWire.burst, atMs: nowMs)
        self.nowMs = nowMs
    }

    /// The state once `e` was accepted under `grants` (the same rate `accept` checked): seq advances, an event takes a token, an answered id or a matched ref is spent.
    func after(_ e: ConnectorEvent, grants: Grants) -> SeqState {
        if case .event = e { return committing(e, refilled: bucket.refilled(nowMs: nowMs, perMinute: grants.eventsPerMinute, burst: grants.burst)) }
        return committing(e, refilled: bucket)
    }

    /// `after` with the bucket already refilled for this line, so `accept` refills once for the check and the commit.
    func committing(_ e: ConnectorEvent, refilled: RateBucket) -> SeqState {
        var s = self
        switch e {
        case .event(let seq, let domain):
            s.lastSeq = seq
            s.bucket = refilled
            s.bucket.units -= RateBucket.tokenUnits
            if case .postResult(let ref, _) = domain { s.issuedRefs.remove(ref.value) }
        case .response(let id, _): s.issued[id] = nil
        case .initialized: break
        }
        return s
    }
}

// MARK: - Snapshot

/// All the desktop, the menu and world-view.json (by way of world.db) ever see: enums and counts, no text. Times are host stamps.
struct ConnectorSnapshot: Equatable {
    var state = ConnectorState.starting
    var retryAfterS = 0
    var presence = PresenceKind.noStatus
    var untilMin = 0
    var presenceAtMs: Int64?
    var letters = 0
    var mentions = 0
    var lastPost: PostOutcome?
    var atMs: Int64?

    static let empty = ConnectorSnapshot()

    /// `atMs` moves only when a value changed, so an identical event leaves the snapshot equal. A presence event
    /// always restamps `presenceAtMs` (untilMin counts from the report time). While revoked or signed out, inbox
    /// and presence events are ignored; a status event lifts that.
    func folding(_ e: DomainEvent, atMs now: Int64) -> ConnectorSnapshot {
        if state == .revoked || state == .needsAuth {
            switch e {
            case .inbox, .presence: return self
            case .status, .postResult: break
            }
        }
        var s = self
        switch e {
        case .status(let state, let retry):
            s.state = state
            s.retryAfterS = retry
            if state == .revoked || state == .needsAuth {   // nothing a revoked or signed-out account reported is still true
                s.letters = 0
                s.mentions = 0
                s.presence = .noStatus
                s.untilMin = 0
                s.presenceAtMs = nil
            }
        case .presence(let kind, let until):
            s.presenceAtMs = now
            s.presence = kind
            s.untilMin = until
        case .inbox(let letters, let mentions):   // totals since the last ack, so they replace
            s.letters = letters
            s.mentions = mentions
        case .postResult(_, let outcome): s.lastPost = outcome
        }
        if s != self { s.atMs = now }
        return s
    }
}

// MARK: - Strict scanner

/// A JSON value read strictly. `.int(nil)` is an integer too big for Int; `.fraction` stands for any number
/// with a fraction or exponent (its value is never needed). `-0` is held as -1: every negative is out of range.
enum StrictJSON {
    case object([(key: String, value: StrictJSON)])
    case array([StrictJSON])
    case string(String)
    case int(Int?)
    case fraction
    case bool(Bool)
    case null
}

/// An object's members by key.
struct StrictFields {
    let members: [(key: String, value: StrictJSON)]
    var count: Int { members.count }
    subscript(_ key: String) -> StrictJSON? { members.first { $0.key == key }?.value }
    var keys: Set<String> { Set(members.map { $0.key }) }
    /// The key set is exactly `wanted`.
    func hasExactly(_ wanted: [String]) -> Bool { members.count == wanted.count && wanted.allSatisfy { self[$0] != nil } }
}

extension StrictJSON {
    var fields: StrictFields? { if case .object(let m) = self { return StrictFields(members: m) } else { return nil } }
}

/// Refuses (nil) anything but an object whose bytes are: whitespace only space, tab or CR; strings of
/// printable ASCII with no backslash and at most 64 bytes; RFC 8259 numbers of at most 24 bytes; no
/// duplicate key; at most 5 levels and 16 members per object or array; nothing after the value.
struct StrictJSONParser {
    static let maxDepth = 5, maxMembers = 16, maxString = 64, maxNumber = 24
    let b: [UInt8]
    var i = 0
    var depth = 0

    static func parse(_ bytes: [UInt8]) -> StrictJSON? {
        var p = StrictJSONParser(b: bytes)
        p.skipSpace()
        guard p.i < bytes.count, bytes[p.i] == 0x7B, let v = p.value() else { return nil }
        p.skipSpace()
        return p.i == bytes.count ? v : nil
    }

    private mutating func skipSpace() { while i < b.count, b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0D { i += 1 } }
    private func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }

    private mutating func value() -> StrictJSON? {
        guard i < b.count else { return nil }
        switch b[i] {
        case 0x7B: return object()
        case 0x5B: return array()
        case 0x22: return string().map { StrictJSON.string($0) }
        case 0x74: return literal("true", .bool(true))
        case 0x66: return literal("false", .bool(false))
        case 0x6E: return literal("null", .null)
        default: return number()
        }
    }

    private mutating func literal(_ word: String, _ v: StrictJSON) -> StrictJSON? {
        let w = Array(word.utf8)
        guard i + w.count <= b.count, Array(b[i..<(i + w.count)]) == w else { return nil }
        i += w.count
        return v
    }

    private mutating func object() -> StrictJSON? {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { return nil }
        i += 1
        var members: [(key: String, value: StrictJSON)] = []
        skipSpace()
        if i < b.count, b[i] == 0x7D { i += 1; return .object(members) }
        while true {
            skipSpace()
            guard i < b.count, b[i] == 0x22, let key = string(), !members.contains(where: { $0.key == key }) else { return nil }
            skipSpace()
            guard i < b.count, b[i] == 0x3A else { return nil }
            i += 1
            skipSpace()
            guard let v = value() else { return nil }
            members.append((key: key, value: v))
            guard members.count <= Self.maxMembers else { return nil }
            skipSpace()
            guard i < b.count else { return nil }
            if b[i] == 0x2C { i += 1; continue }
            if b[i] == 0x7D { i += 1; return .object(members) }
            return nil
        }
    }

    private mutating func array() -> StrictJSON? {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { return nil }
        i += 1
        var items: [StrictJSON] = []
        skipSpace()
        if i < b.count, b[i] == 0x5D { i += 1; return .array(items) }
        while true {
            skipSpace()
            guard let v = value() else { return nil }
            items.append(v)
            guard items.count <= Self.maxMembers else { return nil }
            skipSpace()
            guard i < b.count else { return nil }
            if b[i] == 0x2C { i += 1; continue }
            if b[i] == 0x5D { i += 1; return .array(items) }
            return nil
        }
    }

    /// At the opening quote. Any backslash is refused, so no escape is ever decoded.
    private mutating func string() -> String? {
        i += 1
        let start = i
        while i < b.count {
            let c = b[i]
            if c == 0x22 {
                let s = String(decoding: b[start..<i], as: UTF8.self)
                i += 1
                return s
            }
            guard c >= 0x20, c <= 0x7E, c != 0x5C, i - start < Self.maxString else { return nil }
            i += 1
        }
        return nil
    }

    private mutating func number() -> StrictJSON? {
        let start = i
        while i < b.count, isDigit(b[i]) || b[i] == 0x2B || b[i] == 0x2D || b[i] == 0x2E || b[i] == 0x65 || b[i] == 0x45 { i += 1 }
        let t = Array(b[start..<i])
        guard !t.isEmpty, t.count <= Self.maxNumber else { return nil }
        let negative = t[0] == 0x2D
        var j = negative ? 1 : 0
        let digitsStart = j
        guard j < t.count, isDigit(t[j]) else { return nil }
        if t[j] == 0x30 { j += 1 } else { while j < t.count, isDigit(t[j]) { j += 1 } }   // no leading zero
        let intEnd = j
        var fraction = false
        if j < t.count, t[j] == 0x2E {
            j += 1
            let s = j
            while j < t.count, isDigit(t[j]) { j += 1 }
            guard j > s else { return nil }
            fraction = true
        }
        if j < t.count, t[j] == 0x65 || t[j] == 0x45 {
            j += 1
            if j < t.count, t[j] == 0x2B || t[j] == 0x2D { j += 1 }
            let s = j
            while j < t.count, isDigit(t[j]) { j += 1 }
            guard j > s else { return nil }
            fraction = true
        }
        guard j == t.count else { return nil }
        if fraction { return .fraction }
        guard let n = Int(String(decoding: t[digitsStart..<intEnd], as: UTF8.self)) else { return .int(nil) }
        return .int(negative ? -max(n, 1) : n)
    }
}

// MARK: - accept

enum Sanitize {
    /// A raw line (no newline) in; a typed event with the next state, or a refusal out (on a refusal the host keeps `last`). Pure: the arrival time is `last.nowMs`.
    static func accept(line: Data, grants: Grants, last: SeqState) -> Result<Accepted, Reject> {
        let bytes = [UInt8](line)
        // 0: a token anywhere in the raw bytes, however the line is broken otherwise
        if hasTokenShape(bytes) { return drop(.tokenShape) }
        // 1: size, then the byte set (printable ASCII, space, tab, CR)
        if bytes.count > grants.maxLineBytes { return drop(.oversize) }
        if bytes.contains(where: { !($0 == 0x09 || $0 == 0x0D || ($0 >= 0x20 && $0 <= 0x7E)) }) { return drop(.badJson) }
        // 2: parse, "jsonrpc", top-level keys
        guard let root = StrictJSONParser.parse(bytes), let top = root.fields, case .string("2.0")? = top["jsonrpc"] else { return drop(.badJson) }
        let seq = usableSeq(top)
        // 3: a request (method and id, any other keys): the host answers every one with -32601
        if top["method"] != nil, top["id"] != nil {
            if case .int(let n?)? = top["id"], (0...2147483647).contains(n) { return .failure(.methodNotFound(id: n)) }
            return .failure(.methodNotFound(id: nil))
        }
        guard top.keys.isSubset(of: ["jsonrpc", "id", "method", "params", "result", "error"]) else { return drop(.fieldNotAllowed, seq) }
        // 3: response, or a notification
        switch (top["method"], top["id"]) {
        case (nil, .some(let id)):
            guard case .int(let n?) = id, let request = last.issued[n] else { return .failure(.unknownResponse) }
            return response(id: n, request: request, top: top, grants: grants).map { Accepted(event: $0, next: last.after($0, grants: grants)) }
        case (nil, nil):
            return drop(.fieldNotAllowed)
        case (.some(let method), _):
            // 4: notification
            guard case .string(let name) = method else { return drop(.fieldNotAllowed) }
            guard top.hasExactly(["jsonrpc", "method", "params"]) || (name != "event" && name != "initialized") else { return drop(.fieldNotAllowed, seq) }
            switch name {
            case "initialized":
                guard let p = top["params"]?.fields, p.count == 0 else { return drop(.fieldNotAllowed) }
                return .success(Accepted(event: .initialized, next: last.after(.initialized, grants: grants)))
            case "event": return event(params: top["params"], seq: seq, grants: grants, last: last)
            default: return drop(.unknownType)
            }
        }
    }

    /// `xox` + one lowercase letter + `-`, or `xapp-`, anywhere in the raw bytes.
    static func hasTokenShape(_ bytes: [UInt8]) -> Bool {
        let n = bytes.count
        var i = 0
        while i < n {
            if bytes[i] == 0x78 {   // x
                if i + 4 < n, bytes[i + 1] == 0x6F, bytes[i + 2] == 0x78, bytes[i + 3] >= 0x61, bytes[i + 3] <= 0x7A, bytes[i + 4] == 0x2D { return true }
                if i + 4 < n, bytes[i + 1] == 0x61, bytes[i + 2] == 0x70, bytes[i + 3] == 0x70, bytes[i + 4] == 0x2D { return true }
            }
            i += 1
        }
        return false
    }

    // MARK: responses

    private static func response(id: Int, request: IssuedRequest, top: StrictFields, grants: Grants) -> Result<ConnectorEvent, Reject> {
        let hasResult = top.hasExactly(["jsonrpc", "id", "result"]), hasError = top.hasExactly(["jsonrpc", "id", "error"])
        guard hasResult || hasError else { return drop(.fieldNotAllowed) }
        switch request {
        case .ping, .shutdown:
            guard hasResult, let r = top["result"]?.fields, r.count == 0 else { return drop(.fieldNotAllowed) }
            return .success(.response(id: id, request == .ping ? .pong : .shutdownDone))
        case .initialize:
            if hasResult, let r = top["result"] { return initializeResult(id: id, r, grants: grants) }
            if let e = top["error"] { return initializeError(id: id, e) }
            return drop(.fieldNotAllowed)
        }
    }

    private static func initializeResult(id: Int, _ json: StrictJSON, grants: Grants) -> Result<ConnectorEvent, Reject> {
        // structure and JSON types first
        guard let r = json.fields, r.hasExactly(["protocol", "connector", "capabilities"]),
              case .int(let proto)? = r["protocol"],
              let c = r["connector"]?.fields, c.hasExactly(["id", "version"]), case .string(let cid)? = c["id"], case .string(let ver)? = c["version"],
              let caps = r["capabilities"]?.fields, caps.hasExactly(["emits", "accepts"]),
              let emitNames = strings(caps["emits"]), let acceptNames = strings(caps["accepts"]) else { return drop(.fieldNotAllowed) }
        // then values
        guard let p = proto, (1...255).contains(p), cid == grants.connectorId, let version = parseVersion(ver),
              emitNames.count <= 16, acceptNames.count <= 16, emitNames.allSatisfy(wellFormedCapability), acceptNames.allSatisfy(wellFormedCapability)
        else { return drop(.outOfRange) }
        let emits = EventType.allCases.filter { $0.inbound && emitNames.contains($0.rawValue) }       // unknown names are dropped silently
        let accepts = EventType.allCases.filter { !$0.inbound && acceptNames.contains($0.rawValue) }
        return .success(.response(id: id, .initialize(protocol: p, version: version, emits: emits, accepts: accepts)))
    }

    private static func initializeError(id: Int, _ json: StrictJSON) -> Result<ConnectorEvent, Reject> {
        guard let e = json.fields, e.hasExactly(["code", "message", "data"]), case .int(let code)? = e["code"], case .string(let message)? = e["message"],
              let d = e["data"]?.fields, d.hasExactly(["supported", "requested"]), case .array(let list)? = d["supported"], case .int(let requested)? = d["requested"]
        else { return drop(.fieldNotAllowed) }
        var supported: [Int?] = []
        for item in list {
            guard case .int(let n) = item else { return drop(.fieldNotAllowed) }
            supported.append(n)
        }
        let inRange = supported.compactMap { $0 }.filter { (1...255).contains($0) }
        guard code == -32010, (1...64).contains(message.utf8.count), (1...8).contains(supported.count), inRange.count == supported.count,
              let req = requested, (1...255).contains(req) else { return drop(.outOfRange) }
        return .success(.response(id: id, .unsupportedProtocol(supported: inRange, requested: req)))
    }

    private static func strings(_ json: StrictJSON?) -> [String]? {
        guard case .array(let items)? = json else { return nil }
        var out: [String] = []
        for item in items {
            guard case .string(let s) = item else { return nil }
            out.append(s)
        }
        return out
    }

    /// `\d{1,4}\.\d{1,4}\.\d{1,4}`
    private static func parseVersion(_ s: String) -> ConnectorVersion? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var n: [Int] = []
        for part in parts {
            guard (1...4).contains(part.utf8.count), part.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let v = Int(part) else { return nil }
            n.append(v)
        }
        return ConnectorVersion(major: n[0], minor: n[1], patch: n[2])
    }

    /// `[a-z0-9.]{1,48}@[1-9][0-9]{0,3}`
    private static func wellFormedCapability(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...48).contains(parts[0].utf8.count), (1...4).contains(parts[1].utf8.count) else { return false }
        let name = parts[0].utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E }
        let v = Array(parts[1].utf8)
        return name && v[0] >= 0x31 && v[0] <= 0x39 && v.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    // MARK: events

    private static func event(params: StrictJSON?, seq early: UInt32?, grants: Grants, last: SeqState) -> Result<Accepted, Reject> {
        // 5: envelope keys and types, catalogue, grant
        guard let p = params?.fields, p.hasExactly(["type", "v", "seq", "data"]), case .string(let typeName)? = p["type"], case .int(let v)? = p["v"],
              case .int(let seqRaw)? = p["seq"], let data = p["data"]?.fields else { return drop(.fieldNotAllowed, early) }
        guard let version = v, let type = EventType(rawValue: "\(typeName)@\(version)"), type.inbound else { return drop(.unknownType, early) }
        guard grants.emits.contains(type) else { return drop(.notGranted, early) }
        // 6: the data keys are exactly the schema's
        let ints: [(key: String, max: Int)], strs: [String]
        switch type {
        case .connectorStatus: ints = [("retryAfterS", 3600)]; strs = ["state"]
        case .slackPresence: ints = [("untilMin", 1440)]; strs = ["kind"]
        case .slackInbox: ints = [("letters", 99), ("mentions", 99)]; strs = []
        case .slackPostResult: ints = []; strs = ["ref", "outcome"]
        case .jebAck, .jebPost: return drop(.unknownType, early)
        }
        guard data.hasExactly(ints.map { $0.key } + strs) else { return drop(.fieldNotAllowed, early) }
        // 7: JSON types for every slot, then sign and bounds
        var numbers: [String: Int?] = [:], texts: [String: String] = [:]
        for slot in ints {
            guard case .int(let n)? = data[slot.key] else { return drop(.fieldNotAllowed, early) }
            numbers[slot.key] = n
        }
        for key in strs {
            guard case .string(let s)? = data[key] else { return drop(.fieldNotAllowed, early) }
            texts[key] = s
        }
        guard let seqValue = seqRaw, (0...4294967295).contains(seqValue) else { return drop(.outOfRange) }
        let seq = UInt32(seqValue)
        var value: [String: Int] = [:]
        for slot in ints {
            guard let n = numbers[slot.key] ?? nil, n >= 0, n <= 4294967295 else { return drop(.outOfRange, seq) }
            value[slot.key] = slot.key == "untilMin" ? min(((n + 14) / 15) * 15, slot.max) : min(n, slot.max)   // a small off-step value rounds up, never to 0 = no expiry
        }
        // 8: enums and refs
        let domain: DomainEvent
        switch type {
        case .connectorStatus:
            guard let state = ConnectorState(rawValue: texts["state"] ?? "") else { return drop(.outOfRange, seq) }
            domain = .status(state, retryAfterS: value["retryAfterS"] ?? 0)
        case .slackPresence:
            guard let kind = PresenceKind(rawValue: texts["kind"] ?? "") else { return drop(.outOfRange, seq) }
            domain = .presence(kind, untilMin: value["untilMin"] ?? 0)
        case .slackInbox:
            domain = .inbox(letters: value["letters"] ?? 0, mentions: value["mentions"] ?? 0)
        case .slackPostResult:
            guard let outcome = PostOutcome(rawValue: texts["outcome"] ?? ""), let ref = refValue(texts["ref"] ?? ""), last.issuedRefs.contains(ref) else { return drop(.outOfRange, seq) }
            domain = .postResult(ref: PostRef(value: ref), outcome: outcome)
        case .jebAck, .jebPost: return drop(.unknownType, seq)
        }
        // 10, 11
        if let l = last.lastSeq, seq <= l { return drop(.seqRegressed, seq) }
        let bucket = last.bucket.refilled(nowMs: last.nowMs, perMinute: grants.eventsPerMinute, burst: grants.burst)
        guard bucket.units >= RateBucket.tokenUnits else { return drop(.rateLimited, seq) }
        let accepted = ConnectorEvent.event(seq: seq, domain)
        return .success(Accepted(event: accepted, next: last.committing(accepted, refilled: bucket)))   // the bucket the check used
    }

    /// 8 lowercase hex digits.
    private static func refValue(_ s: String) -> UInt32? {
        guard s.utf8.count == 8, s.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }) else { return nil }
        return UInt32(s, radix: 16)
    }

    /// The plugin's own seq, when this is an event notification and the seq reads as 0...4294967295; else nil.
    private static func usableSeq(_ top: StrictFields) -> UInt32? {
        guard top["id"] == nil, case .string("event")? = top["method"], let p = top["params"]?.fields, case .int(let n?)? = p["seq"],
              (0...4294967295).contains(n) else { return nil }
        return UInt32(n)
    }

    private static func drop<T>(_ reason: RejectReason, _ seq: UInt32? = nil) -> Result<T, Reject> {
        .failure(.dropped(reason, seq: seq))
    }
}
