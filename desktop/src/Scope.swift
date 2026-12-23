// The Slack scope file (docs/design/connectors.md, 3.17): jebHome/scope.json, an opt-in filter on what the Claude Code mod records of
// Slack calls. It is written only by the app, at 0600, and holds only Slack IDs the owner chose: never a name or a label.
//
//   {"v":1,"on":true,"channels":["C024BE7LR"],"people":["U012AB3CD"]}
//   {"v":1,"on":true,"dms":false,"channels":[...],"people":[...]}   (`dms` is written only when false; absent means true)
//
// Canonical bytes: this key order, no spaces, each list sorted and unique, one trailing newline, at most 2048 bytes in all. The mod
// reads the file strictly (mod/hooks/scope.ts); `decode` here accepts exactly what the mod accepts. Foundation only (the file's
// path, read and write are in ScopeFile.swift).

import Foundation

struct SlackScope: Equatable {
    static let maxItems = 50
    static let maxBytes = 2048

    enum Kind { case channel, person }

    var isOn: Bool
    /// Whether direct messages are counted; the file carries it only when false.
    var dms: Bool = true
    var channels: [String]
    var people: [String]

    /// The ID if `raw` (after trimming) has the shape of a Slack ID of that kind: a channel, group or DM ID (C, G or D) or a user ID
    /// (U or W), then 8 to 14 capitals or digits. Nothing else, so no name, link or `#` form gets in.
    static func parseID(_ raw: String, kind: Kind) -> String? {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lead: Set<Character> = kind == .channel ? ["C", "G", "D"] : ["U", "W"]
        guard (9...15).contains(id.utf8.count), let first = id.first, lead.contains(first) else { return nil }
        guard id.utf8.allSatisfy({ ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x30 && $0 <= 0x39) }) else { return nil }
        return id
    }

    /// `raw` exactly, if it may be picked: an ID of its kind, and for a channel not a DM (D…). A DM is never a pick, so the scope file's
    /// lists never hold one; `parseID` still knows D IDs, as a call can name a DM.
    static func pickID(_ raw: String, kind: Kind) -> String? {
        guard let id = parseID(raw, kind: kind), kind == .person || id.first != "D" else { return nil }
        return id
    }

    /// The canonical bytes. An item that is not a valid pick of its kind (a DM ID included) is left out, duplicates collapse, each list is sorted, and a list
    /// past `maxItems` keeps its first `maxItems` in that order (the picker holds the limit, so this is a backstop, never a surprise).
    func encode() -> Data {
        func clean(_ items: [String], _ kind: Kind) -> [String] {
            let valid = Set(items.compactMap { SlackScope.pickID($0, kind: kind) })
            return Array(valid.sorted().prefix(SlackScope.maxItems))
        }
        func list(_ items: [String]) -> String { "[" + items.map { "\"\($0)\"" }.joined(separator: ",") + "]" }
        let dmsKey = dms ? "" : "\"dms\":false,"
        let text = "{\"v\":1,\"on\":\(isOn ? "true" : "false"),\(dmsKey)\"channels\":\(list(clean(channels, .channel))),\"people\":\(list(clean(people, .person)))}\n"
        return Data(text.utf8)
    }

    /// The scope a file's bytes hold, or nil when they are not a scope file: over `maxBytes`, not a JSON object with exactly the keys
    /// v, on, channels and people (and optionally a boolean dms), a `v` other than 1, a non-boolean `on` or `dms`, an ID of the wrong shape (or a DM ID), or a list that is unsorted,
    /// has a duplicate or holds more than `maxItems`.
    static func decode(_ data: Data) -> SlackScope? {
        guard data.count <= maxBytes,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(obj.keys) == ["v", "on", "channels", "people"] || Set(obj.keys) == ["v", "on", "dms", "channels", "people"],
              let v = obj["v"] as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID(), v.doubleValue == 1,
              let on = obj["on"] as? NSNumber, CFGetTypeID(on) == CFBooleanGetTypeID(),
              let channels = ids(obj["channels"], .channel), let people = ids(obj["people"], .person) else { return nil }
        var dms = true
        if let raw = obj["dms"] {
            guard let flag = raw as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { return nil }
            dms = flag.boolValue
        }
        return SlackScope(isOn: on.boolValue, dms: dms, channels: channels, people: people)
    }

    private static func ids(_ value: Any?, _ kind: Kind) -> [String]? {
        guard let items = value as? [Any], items.count <= maxItems else { return nil }
        var out: [String] = []
        for item in items {
            guard let s = item as? String, pickID(s, kind: kind) == s else { return nil }
            if let last = out.last, last >= s { return nil }   // sorted, and so unique
            out.append(s)
        }
        return out
    }
}
