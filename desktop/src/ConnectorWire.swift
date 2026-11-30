// The connector wire (docs/design/connectors.md, 3.4 and 3.5): the event catalogue, the enums every
// field is checked against, and the encoders for the host's side of the line protocol. Nothing here
// reads a plugin's line (that is Sanitize.swift) and nothing runs on its own.
//
// Every encoder builds one compact JSON line by plain concatenation, in a fixed key order, ending in a
// single "\n". Every string it writes is printable ASCII: a value outside what its field allows makes
// the encoder return nil instead of a line, and no plugin text is ever echoed.

import Foundation

/// The v1 catalogue, in catalogue order (3.5). Each case is `name@version`.
enum EventType: String, CaseIterable {
    case connectorStatus = "connector.status@1"
    case slackPresence = "slack.presence@1"
    case slackInbox = "slack.inbox@1"
    case slackPostResult = "slack.post.result@1"
    case jebAck = "jeb.ack@1"
    case jebPost = "jeb.post@1"

    var name: String { String(rawValue[..<(rawValue.firstIndex(of: "@") ?? rawValue.endIndex)]) }
    var version: Int { rawValue.firstIndex(of: "@").flatMap { Int(rawValue[rawValue.index(after: $0)...]) } ?? 1 }
    /// Plugin to host; the rest go host to plugin.
    var inbound: Bool {
        switch self {
        case .connectorStatus, .slackPresence, .slackInbox, .slackPostResult: return true
        case .jebAck, .jebPost: return false
        }
    }
}

enum ConnectorState: String { case starting, connected, offline, rateLimited = "rate_limited", needsAuth = "needs_auth", revoked, error }
/// `noStatus` is "none" on the wire; a case named `none` would collide with Optional's.
enum PresenceKind: String { case noStatus = "none", meeting, lunch, focus, away, vacation, sick, commuting, other }
enum PostOutcome: String { case posted, rateLimited = "rate_limited", notInChannel = "not_in_channel", revoked, failed }
enum AckWhat: String { case inbox }
enum PostTemplate: String { case farmReport = "farm_report", harvestDone = "harvest_done", backFromBreak = "back_from_break" }
enum ShutdownReason: String { case appQuit = "app_quit", disabled, handover, update, parked }
/// Declaration order is the fixed order of every per-reason listing (the host's status.json).
enum RejectReason: String, CaseIterable {
    case oversize, badJson = "bad_json", unknownType = "unknown_type", notGranted = "not_granted"
    case fieldNotAllowed = "field_not_allowed", outOfRange = "out_of_range", seqRegressed = "seq_regressed"
    case rateLimited = "rate_limited", tokenShape = "token_shape"
}

/// A reference the host issued for one post; the wire carries it as 8 lowercase hex digits.
struct PostRef: Hashable {
    let value: UInt32
    var hex: String {
        let h = String(value, radix: 16)
        return String(repeating: "0", count: 8 - h.count) + h
    }
}

struct ConnectorVersion: Equatable { let major: Int, minor: Int, patch: Int }

enum ConnectorWire {
    static let protocolVersion = 1
    static let supportedProtocols = [1]
    static let pingEveryS = 60
    static let maxLineBytes = 16384
    static let eventsPerMinute = 30
    static let burst = 10

    // MARK: host to plugin

    static func initialize(id: Int, hostVersion: String, grants: Grants) -> Data? {
        guard (1...2147483647).contains(id),
              fits(hostVersion, 32, { isAlnum($0) || $0 == 0x2E || $0 == 0x2B || $0 == 0x2D }),
              fits(grants.connectorId, 64, { isLower($0) || isDigit($0) || $0 == 0x2E || $0 == 0x2D }),
              (1...maxLineBytes).contains(grants.maxLineBytes), (1...eventsPerMinute).contains(grants.eventsPerMinute) else { return nil }
        let host = "{\"name\":\"jeb-desktop\",\"version\":\"\(hostVersion)\"}"
        let list = { (types: [EventType]) in "[" + types.map { "\"\($0.rawValue)\"" }.joined(separator: ",") + "]" }
        return line("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"initialize\",\"params\":{\"protocol\":\(protocolVersion),\"host\":\(host),"
            + "\"connector\":{\"id\":\"\(grants.connectorId)\"},\"grants\":{\"emits\":\(list(grants.offeredEmits)),\"accepts\":\(list(grants.offeredAccepts))},"
            + "\"limits\":{\"maxLineBytes\":\(grants.maxLineBytes),\"eventsPerMinute\":\(grants.eventsPerMinute),\"pingEveryS\":\(pingEveryS)}}}")
    }

    static func ping(id: Int) -> Data? {
        guard (1...2147483647).contains(id) else { return nil }
        return line("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"ping\"}")
    }

    static func shutdown(id: Int, reason: ShutdownReason) -> Data? {
        guard (1...2147483647).contains(id) else { return nil }
        return line("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"shutdown\",\"params\":{\"reason\":\"\(reason.rawValue)\"}}")
    }

    static func ack(seq: UInt32, what: AckWhat) -> Data { event(.jebAck, seq: seq, data: "{\"what\":\"\(what.rawValue)\"}") }

    /// Host-generated text only: 1...280 bytes of printable ASCII, else nil.
    static func post(seq: UInt32, ref: PostRef, template: PostTemplate, text: String) -> Data? {
        guard (1...280).contains(text.utf8.count), let quoted = quote(text) else { return nil }
        return event(.jebPost, seq: seq, data: "{\"ref\":\"\(ref.hex)\",\"template\":\"\(template.rawValue)\",\"text\":\(quoted)}")
    }

    /// `seq` is the plugin's own number when it was a usable one, else null.
    static func rejected(seq: UInt32?, reason: RejectReason) -> Data {
        line("{\"jsonrpc\":\"2.0\",\"method\":\"rejected\",\"params\":{\"seq\":\(seq.map(String.init) ?? "null"),\"reason\":\"\(reason.rawValue)\"}}")
    }

    /// The request's id is echoed only when it is an int 0...2147483647; no plugin text is.
    static func methodNotFound(id: Int?) -> Data {
        let echoed = id.flatMap { (0...2147483647).contains($0) ? String($0) : nil } ?? "null"
        return line("{\"jsonrpc\":\"2.0\",\"id\":\(echoed),\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}")
    }

    /// What the host writes back for a refusal; a response nobody asked for gets no reply.
    static func reply(to reject: Reject) -> Data? {
        switch reject {
        case .dropped(let reason, let seq): return rejected(seq: seq, reason: reason)
        case .methodNotFound(let id): return methodNotFound(id: id)
        case .unknownResponse: return nil
        }
    }

    // MARK: building blocks

    private static func event(_ type: EventType, seq: UInt32, data: String) -> Data {
        line("{\"jsonrpc\":\"2.0\",\"method\":\"event\",\"params\":{\"type\":\"\(type.name)\",\"v\":\(type.version),\"seq\":\(seq),\"data\":\(data)}}")
    }

    private static func line(_ s: String) -> Data { Data((s + "\n").utf8) }

    /// A JSON string literal for printable ASCII (the quote and the backslash escaped); nil for anything else.
    private static func quote(_ s: String) -> String? {
        var out = "\""
        for c in s.utf8 {
            guard c >= 0x20, c <= 0x7E else { return nil }
            if c == 0x22 || c == 0x5C { out += "\\" }
            out.unicodeScalars.append(Unicode.Scalar(c))
        }
        return out + "\""
    }

    private static func fits(_ s: String, _ max: Int, _ ok: (UInt8) -> Bool) -> Bool {
        !s.isEmpty && s.utf8.count <= max && s.utf8.allSatisfy(ok)
    }
    private static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    private static func isLower(_ c: UInt8) -> Bool { c >= 0x61 && c <= 0x7A }
    private static func isAlnum(_ c: UInt8) -> Bool { isDigit(c) || isLower(c) || (c >= 0x41 && c <= 0x5A) }
}
