// Spotlight: what goes into a story ask (docs/design/story-engine.md 2.9 and 2.10, chunk 3.7). Pure: it takes the cast, the currents
// (kind and strength only), the live gists, the recent log summaries, the open thread's title and the ask's own id, slot, day and
// time, and returns the `StoryAsk` and its canonical bytes. It reads no source, no name outside the story and no link between an
// entity and a current: the cast is ranked without them.
//
// The bytes are written by hand (sorted keys, compact, a trailing newline) so they are the same on every machine and run; the
// ask contract fixture (mod/tests/fixtures/story-contract.ts) holds a sample of exactly this shape. When the bytes exceed the
// budget, items go one at a time, re-measuring each time: the oldest recent row, then the oldest do-not-repeat gist, then the
// lowest-ranked cast member, then the weakest current.
//
// Foundation only.

import Foundation

/// One entity as the ask builder sees it. The `name` is the story's own name for it.
public struct SpotlightEntity: Equatable {
    public let id: String, kind: String, name: String, role: String, state: String
    public let anchor: Bool
    public let seenAt: Date
    public let plugin: String
    public init(id: String, kind: String, name: String, role: String, state: String, anchor: Bool, seenAt: Date, plugin: String = "core") {
        self.id = id; self.kind = kind; self.name = name; self.role = role; self.state = state; self.anchor = anchor; self.seenAt = seenAt; self.plugin = plugin
    }
}

/// A current's kind and its strength as of `asOf`; the spotlight fades it to the ask's time.
public struct SpotlightCurrent: Equatable {
    public let kind: CurrentKind
    public let milli: Int
    public let asOf: Date
    public init(kind: CurrentKind, milli: Int, asOf: Date) { self.kind = kind; self.milli = milli; self.asOf = asOf }
}

public struct SpotlightInput {
    public var entities: [SpotlightEntity]
    public var currents: [SpotlightCurrent]
    /// Live gists, oldest first.
    public var gists: [String]
    /// Recent story log summaries, oldest first.
    public var recent: [String]
    /// The open thread's title, if there is one.
    public var thread: String?
    public var theme: String
    public var slot: String
    public var day: String
    public var at: Date
    public var id: String
    /// The wall time the ask is written at, when the sim runs ahead of it (a dev time skip): the file's `at`, which the mod checks
    /// against its own clock. Nil: `at`. The currents still fade at `at`.
    public var stamp: Date?
    /// The switched-off add-ons: their entities are left out of the cast.
    public var off: Set<String>
    public init(entities: [SpotlightEntity], currents: [SpotlightCurrent], gists: [String], recent: [String], thread: String?, theme: String, slot: String, day: String, at: Date, id: String,
                stamp: Date? = nil, off: Set<String> = []) {
        self.entities = entities; self.currents = currents; self.gists = gists; self.recent = recent; self.thread = thread
        self.theme = theme; self.slot = slot; self.day = day; self.at = at; self.id = id; self.stamp = stamp; self.off = off
    }
}

public struct AskCast: Equatable { public let id: String, kind: String, name: String, role: String }
public struct AskCurrent: Equatable { public let kind: String, strength: Int }

/// The ask as written: the same fields as the contract, in the order the bytes use (sorted by key).
public struct StoryAsk: Equatable {
    public var at: Int
    public var cast: [AskCast]
    public var currents: [AskCurrent]
    public var day: String
    public var doNotRepeat: [String]
    public var id: String
    public var recent: [String]
    public var slot: String
    public var theme: String
    public var thread: String
    public var ttl: Int
    public var v: Int
}

public enum Spotlight {
    public static let version = 1

    /// The ask for `input`, trimmed to `maxBytes`, and its canonical bytes.
    public static func build(_ input: SpotlightInput, maxBytes: Int = Limits.askMaxBytes) -> (ask: StoryAsk, bytes: Data) {
        var ask = StoryAsk(at: Int((input.stamp ?? input.at).timeIntervalSince1970), cast: cast(input.entities.filter { !input.off.contains($0.plugin) }), currents: currents(input.currents, at: input.at),
                           day: input.day, doNotRepeat: Array(input.gists.suffix(Limits.doNotRepeatMax)), id: input.id,
                           recent: Array(input.recent.suffix(Limits.recentMax)), slot: input.slot, theme: input.theme, thread: input.thread ?? "",
                           ttl: Limits.askTTL, v: version)
        var bytes = encode(ask)
        while bytes.count > maxBytes {
            if !ask.recent.isEmpty { ask.recent.removeFirst() }
            else if !ask.doNotRepeat.isEmpty { ask.doNotRepeat.removeFirst() }
            else if !ask.cast.isEmpty { ask.cast.removeLast() }
            else if !ask.currents.isEmpty { ask.currents.removeLast() }
            else { break }
            bytes = encode(ask)
        }
        return (ask, bytes)
    }

    private static func stateRank(_ s: String) -> Int {
        switch s {
        case "here", "new": return 0
        case "dormant": return 1
        default: return 2
        }
    }

    /// State (here and new, then dormant, then leaving), anchors, the most recently seen, then id. Gone is never listed.
    private static func cast(_ entities: [SpotlightEntity]) -> [AskCast] {
        entities.filter { $0.state != "gone" }.sorted { a, b in
            if stateRank(a.state) != stateRank(b.state) { return stateRank(a.state) < stateRank(b.state) }
            if a.anchor != b.anchor { return a.anchor }
            if a.seenAt != b.seenAt { return a.seenAt > b.seenAt }
            return a.id < b.id
        }.prefix(Limits.castMax).map { AskCast(id: $0.id, kind: $0.kind, name: $0.name, role: $0.role) }
    }

    /// Each strength faded to the ask's time; those under the faded floor dropped; the strongest eight, ties by kind.
    private static func currents(_ list: [SpotlightCurrent], at: Date) -> [AskCurrent] {
        list.map { AskCurrent(kind: $0.kind.rawValue, strength: Currents.fade($0.milli, elapsed: at.timeIntervalSince($0.asOf), halfLife: $0.kind.halfLife)) }
            .filter { $0.strength >= Currents.fadedBelow }
            .sorted { $0.strength != $1.strength ? $0.strength > $1.strength : $0.kind < $1.kind }
            .prefix(Limits.currentsMax).map { $0 }
    }

    // MARK: Bytes

    static func encode(_ a: StoryAsk) -> Data {
        let cast = a.cast.map { "{\"id\":\(str($0.id)),\"kind\":\(str($0.kind)),\"name\":\(str($0.name)),\"role\":\(str($0.role))}" }.joined(separator: ",")
        let currents = a.currents.map { "{\"kind\":\(str($0.kind)),\"strength\":\($0.strength)}" }.joined(separator: ",")
        let s = "{\"at\":\(a.at),\"cast\":[\(cast)],\"currents\":[\(currents)],\"day\":\(str(a.day)),\"do_not_repeat\":[\(a.doNotRepeat.map(str).joined(separator: ","))],"
            + "\"id\":\(str(a.id)),\"recent\":[\(a.recent.map(str).joined(separator: ","))],\"slot\":\(str(a.slot)),\"theme\":\(str(a.theme)),"
            + "\"thread\":\(str(a.thread)),\"ttl\":\(a.ttl),\"v\":\(a.v)}\n"
        return Data(s.utf8)
    }

    /// A JSON string: quote, backslash and the control characters escaped, everything else as it is (UTF-8).
    static func str(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}
