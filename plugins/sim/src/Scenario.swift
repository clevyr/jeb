// A scenario is one JSON file in plugins/sim/scenarios/: how the simulator answers the handshake, what it
// emits and waits for, and how it reacts to shutdown and end of input. Loading checks the whole file, so a
// typo fails at load and not halfway through a run.

import Foundation

enum SimPolicy: String, Decodable {
    case comply   // answer shutdown, then exit 0 (end of input: exit 0)
    case exit     // exit 0 without answering
    case ignore   // do nothing
}

struct SimHandshake: Decodable {
    var reply: String                 // ok | silent | unsupported | protocol:N
    var protocolVersion: Int?
    var version: String?
    enum CodingKeys: String, CodingKey { case reply, protocolVersion = "protocol", version }
}

/// A JSON value inside an emit's data. `{"rand":[lo,hi]}` stands for a seeded integer.
enum SimValue: Decodable {
    case int(Int)
    case text(String)
    case flag(Bool)
    case list([SimValue])
    case object([String: SimValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Int.self) { self = .int(n) }
        else if let b = try? c.decode(Bool.self) { self = .flag(b) }
        else if let s = try? c.decode(String.self) { self = .text(s) }
        else if let a = try? c.decode([SimValue].self) { self = .list(a) }
        else { self = .object(try c.decode([String: SimValue].self)) }
    }

    /// Compact JSON with sorted keys, so the same value always gives the same text.
    func json(_ rng: inout SimRNG) -> String {
        switch self {
        case .int(let n): return String(n)
        case .text(let s): return SimWire.quote(s)
        case .flag(let b): return b ? "true" : "false"
        case .list(let a):
            var parts: [String] = []
            for item in a { parts.append(item.json(&rng)) }
            return "[" + parts.joined(separator: ",") + "]"
        case .object(let o):
            if o.count == 1, case .list(let bounds)? = o["rand"], bounds.count == 2, case .int(let lo) = bounds[0], case .int(let hi) = bounds[1] {
                return String(rng.range(lo, hi))
            }
            var parts: [String] = []
            for key in o.keys.sorted() { parts.append(SimWire.quote(key) + ":" + o[key]!.json(&rng)) }
            return "{" + parts.joined(separator: ",") + "}"
        }
    }
}

struct SimStep: Decodable {
    var emit: String?
    var data: SimValue?
    var seq: Int?
    var repeatCount: Int?
    var wait: String?
    var raw: String?
    var pad: Int?
    var token: String?
    var expect: String?
    var exit: Int?
    var stderr: String?
    var abort: Bool?
    enum CodingKeys: String, CodingKey { case emit, data, seq, repeatCount = "repeat", wait, raw, pad, token, expect, exit, stderr, abort }
}

enum SimScenarioError: Error, Equatable {
    case badName, unreadable, invalid(String)
}

struct SimScenario: Decodable {
    static let defaultLifetimeMs = 30000
    static let waits: Set<String> = ["initialized", "ping", "ack", "shutdown", "eof"]
    static let rejectReasons: Set<String> = ["oversize", "bad_json", "unknown_type", "not_granted", "field_not_allowed", "out_of_range", "seq_regressed", "rate_limited", "token_shape"]

    var v: Int
    var name: String
    var seed: Int
    var handshake: SimHandshake?
    var onShutdown: SimPolicy
    var onEOF: SimPolicy
    var lifetimeMs: Int?
    var answerPings: Bool
    var noRead: Bool
    var steps: [SimStep]

    enum CodingKeys: String, CodingKey { case v, name, seed, handshake, onShutdown, onEOF, lifetimeMs, answerPings, noRead, steps }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(Int.self, forKey: .v)
        name = try c.decode(String.self, forKey: .name)
        seed = try c.decodeIfPresent(Int.self, forKey: .seed) ?? 1
        handshake = try c.decodeIfPresent(SimHandshake.self, forKey: .handshake)
        onShutdown = try c.decodeIfPresent(SimPolicy.self, forKey: .onShutdown) ?? .comply
        onEOF = try c.decodeIfPresent(SimPolicy.self, forKey: .onEOF) ?? .exit
        lifetimeMs = try c.decodeIfPresent(Int.self, forKey: .lifetimeMs)
        answerPings = try c.decodeIfPresent(Bool.self, forKey: .answerPings) ?? true
        noRead = try c.decodeIfPresent(Bool.self, forKey: .noRead) ?? false
        steps = try c.decodeIfPresent([SimStep].self, forKey: .steps) ?? []
    }

    /// An empty scenario that complies with everything (live mode runs on one).
    init(name: String, seed: Int) {
        v = 1
        self.name = name
        self.seed = seed
        handshake = nil
        onShutdown = .comply
        onEOF = .exit
        lifetimeMs = nil
        answerPings = true
        noRead = false
        steps = []
    }

    /// The name is 1 to 40 characters of [a-z0-9-] and is the file name without ".json".
    static func validName(_ name: String) -> Bool {
        (1...40).contains(name.utf8.count) && name.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
    }

    static func load(name: String, dir: String) throws -> SimScenario {
        guard validName(name) else { throw SimScenarioError.badName }
        guard let data = FileManager.default.contents(atPath: dir + "/" + name + ".json") else { throw SimScenarioError.unreadable }
        let s = try JSONDecoder().decode(SimScenario.self, from: data)
        try s.validate(fileName: name)
        return s
    }

    func validate(fileName: String) throws {
        func bad(_ why: String) -> SimScenarioError { .invalid(why) }
        guard v == 1 else { throw bad("v must be 1") }
        guard name == fileName else { throw bad("name must match the file name") }
        if let l = lifetimeMs, !(1...600000).contains(l) { throw bad("lifetimeMs out of range") }
        if let h = handshake {
            let ok = h.reply == "ok" || h.reply == "silent" || h.reply == "unsupported" || (h.reply.hasPrefix("protocol:") && Int(h.reply.dropFirst(9)) != nil)
            guard ok else { throw bad("unknown handshake reply") }
        }
        for (i, s) in steps.enumerated() {
            let ops = [s.emit != nil, s.raw != nil, s.wait != nil, s.exit != nil, s.stderr != nil, s.abort == true].filter { $0 }.count
            guard ops == 1 else { throw bad("step \(i) needs exactly one of emit, raw, wait, exit, stderr, abort") }
            if let w = s.wait, !Self.waits.contains(w) { throw bad("step \(i): unknown wait") }
            if let e = s.expect, !Self.rejectReasons.contains(e) { throw bad("step \(i): unknown expect") }
            if let t = s.token, t != "bot", t != "app" { throw bad("step \(i): token must be bot or app") }
            if let r = s.repeatCount, !(1...100000).contains(r) { throw bad("step \(i): repeat out of range") }
            if let p = s.pad, !(0...(1 << 22)).contains(p) { throw bad("step \(i): pad out of range") }
            if let c = s.exit, !(0...255).contains(c) { throw bad("step \(i): exit code out of range") }
            if let q = s.seq, !(0...4294967295).contains(q) { throw bad("step \(i): seq out of range") }
        }
    }
}
