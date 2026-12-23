// What changed between two `jebsim play` outputs (dev only): `jebsim compare` and the Dev menu. Generated ids are normalized away first
// (entity ids become names, row and current ids are dropped), then the difference is summarized in short lines.
// Pure and deterministic: no file, clock or locale access.
//
// Foundation only.

import Foundation

public enum SimCompare {
    public enum Result: Equatable { case same; case changed([String]); case invalid(String) }

    /// Items listed per kind before "... and N more".
    private static let itemCap = 8

    private struct Header { let days: Int; let seed: UInt64; let creative: String; let start: String; let zone: String; let hours: String }

    private enum Section: String, CaseIterable {
        case entities = "== entities", gists = "== gists", plants = "== plants", beats = "== beats", currents = "== currents"
    }

    /// A normalized output: every line by section (nil: the lines before the first one).
    private struct Play {
        var head: [String] = []
        var rows: [Section: [String]] = [:]
        var all: [String] { head + Section.allCases.flatMap { s in rows[s].map { [s.rawValue] + $0 } ?? [] } }
    }

    private struct Entity { let name: String; let fields: [(String, String)] }

    /// An item of a kind: the short text shown, and the whole row for when two short texts would read alike.
    private struct Item { let short: String; let full: String }

    /// Two `jebsim play` outputs.
    public static func compare(before: String, after: String) -> Result {
        guard let a = header(before) else { return .invalid("the first output has no play header") }
        guard let b = header(after) else { return .invalid("the second output has no play header") }
        var differ: [String] = []
        if a.days != b.days { differ.append("days (\(a.days) and \(b.days))") }
        if a.seed != b.seed { differ.append("seed (\(a.seed) and \(b.seed))") }
        if a.creative != b.creative { differ.append("creative (\(a.creative) and \(b.creative))") }
        if a.zone != b.zone { differ.append("zone (\(a.zone) and \(b.zone))") }
        if !differ.isEmpty { return .invalid("the runs differ in " + differ.joined(separator: ", ")) }
        let old = normalize(before), new = normalize(after)
        if old.all == new.all { return .same }
        return .changed(summary(old, new))
    }

    /// File name for a play output's saved baseline, from its header line; nil when it has none.
    public static func baselineName(_ play: String) -> String? {
        guard let h = header(play) else { return nil }
        let zone = h.zone.replacingOccurrences(of: "/", with: "_")
        let allowed = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_+-"
        guard zone.allSatisfy({ allowed.contains($0) }) else { return nil }
        return "baseline-days\(h.days)-seed\(h.seed)-creative-\(h.creative)-\(zone).txt"
    }

    private static func lines(_ text: String) -> [String] {
        var out = text.components(separatedBy: "\n")
        if out.last == "" { out.removeLast() }
        return out
    }

    private static func header(_ text: String) -> Header? {
        let parts = (lines(text).first ?? "").components(separatedBy: " ")
        let keys = ["days", "seed", "creative", "start", "zone", "hours"]
        guard parts.count == keys.count + 1, parts[0] == "play" else { return nil }
        var values: [String] = []
        for (part, key) in zip(parts.dropFirst(), keys) {
            guard part.hasPrefix(key + "="), part.count > key.count + 1 else { return nil }
            values.append(String(part.dropFirst(key.count + 1)))
        }
        guard let days = Int(values[0]), let seed = UInt64(values[1]), values[2] == "on" || values[2] == "off" else { return nil }
        return Header(days: days, seed: seed, creative: values[2], start: values[3], zone: values[4], hours: values[5])
    }

    // MARK: - Normalizing

    private static func normalize(_ text: String) -> Play {
        var play = Play()
        var section: Section?
        for line in lines(text) {
            if let s = Section(rawValue: line) { section = s; play.rows[s] = play.rows[s] ?? [] }
            else if let s = section { play.rows[s, default: []].append(line) }
            else { play.head.append(line) }
        }
        var names: [String: String] = [:]
        for row in play.rows[.entities] ?? [] {
            if let id = row.components(separatedBy: " ").first, let e = entity(String(row.dropFirst(id.count + 1))) { names[id] = e.name }
        }
        let currents = Set((play.rows[.currents] ?? []).compactMap { row -> String? in
            let t = row.components(separatedBy: " ")
            return t.count > 1 && t[0] == "current" ? t[1] : nil
        })
        // Known ids inside free text (a look, a payload): an entity's becomes its name, a current's goes.
        func scrub(_ s: String) -> String {
            var out = "", word = ""
            func flush() { out += names[word] ?? (currents.contains(word) ? "" : word); word = "" }
            for c in s {
                if c.isASCII && (c.isLetter || c.isNumber) { word.append(c) } else { flush(); out.append(c) }
            }
            flush()
            return out
        }
        /// The row without the columns at `drop`.
        func without(_ row: String, _ drop: Set<Int>) -> String {
            row.components(separatedBy: " ").enumerated().filter { !drop.contains($0.offset) }.map { $0.element }.joined(separator: " ")
        }
        // Entities, currents and links are kept in id order (or by a time not printed), so they are sorted by what is left.
        play.rows[.entities] = play.rows[.entities]?.map { scrub(without($0, [0])) }.sorted()
        play.rows[.currents] = play.rows[.currents]?.map { row -> String in
            if row.hasPrefix("current ") { return scrub(without(row, [1])) }
            if row.hasPrefix("link ") { return scrub(without(row, [2])) }
            return scrub(row)
        }.sorted()
        // The rest are in time order with ids breaking ties: only rows of one time are sorted.
        play.rows[.gists] = play.rows[.gists].map { sortTies($0.map { scrub(without($0, [0, 1])) }) { between($0, " at=", " [") } }
        play.rows[.plants] = play.rows[.plants].map { sortTies($0.map { scrub(without($0, [0])) }) { between($0, " due=", "..") } }
        play.rows[.beats] = play.rows[.beats].map { rows in
            sortTies(rows.map { row -> String in
                guard let bar = row.range(of: " | ") else { return scrub(row) }
                return scrub(String(row[..<bar.lowerBound])) + row[bar.lowerBound...]
            }) { $0.components(separatedBy: " ").prefix(3).joined(separator: " ") }
        }
        return play
    }

    private static func sortTies(_ rows: [String], time: (String) -> String) -> [String] {
        var out: [String] = [], run: [String] = [], last = ""
        for row in rows {
            let t = time(row)
            if t != last { out += run.sorted(); run = []; last = t }
            run.append(row)
        }
        return out + run.sorted()
    }

    private static func between(_ s: String, _ from: String, _ to: String) -> String {
        guard let a = s.range(of: from), let b = s.range(of: to, range: a.upperBound..<s.endIndex) else { return "" }
        return String(s[a.upperBound..<b.lowerBound])
    }

    /// A normalized entity row (no id): `role kind 'name' state anchor= days= origin= look= seen= trait=`.
    private static func entity(_ row: String) -> Entity? {
        guard let open = row.range(of: " '"), let anchor = row.range(of: " anchor=", range: open.upperBound..<row.endIndex),
              let close = row.range(of: "' ", options: .backwards, range: open.upperBound..<anchor.lowerBound) else { return nil }
        let kind = row[..<open.lowerBound].components(separatedBy: " ")
        guard kind.count == 2 else { return nil }
        var fields = [("role", kind[0]), ("kind", kind[1]), ("state", String(row[close.upperBound..<anchor.lowerBound]))]
        var rest = String(row[anchor.upperBound...])
        var key = "anchor"
        for next in ["days", "origin", "look", "seen", "trait"] {
            guard let r = rest.range(of: " \(next)=") else { return nil }
            fields.append((key, String(rest[..<r.lowerBound])))
            rest = String(rest[r.upperBound...]); key = next
        }
        fields.append((key, rest))
        return Entity(name: String(row[open.upperBound..<close.lowerBound]), fields: fields)
    }

    // MARK: - Summarizing

    /// The rows of `a` not matched by one of `b`, counting duplicates, in the order of `a`.
    private static func minus(_ a: [String], _ b: [String]) -> [String] {
        var left: [String: Int] = [:]
        for row in b { left[row, default: 0] += 1 }
        return a.filter { row in
            guard let n = left[row], n > 0 else { return true }
            left[row] = n - 1
            return false
        }
    }

    private static func isDay(_ s: String) -> Bool {
        let c = Array(s)
        return c.count == 10 && c[4] == "-" && c[7] == "-" && c.enumerated().allSatisfy { $0.offset == 4 || $0.offset == 7 || $0.element.isNumber }
    }

    private static func dayRows(_ play: Play) -> [String: String] {
        var out: [String: String] = [:]
        for row in play.head { if let d = row.components(separatedBy: " ").first, isDay(d) { out[d] = row } }
        return out
    }

    private static func summary(_ old: Play, _ new: Play) -> [String] {
        var out: [String] = []
        // Rows that changed and that no line below describes.
        var oldOther = minus(old.all, new.all), newOther = minus(new.all, old.all)
        func described(_ gone: [String], _ came: [String]) {
            oldOther = minus(oldOther, gone); newOther = minus(newOther, came)
        }

        let oldDays = dayRows(old), newDays = dayRows(new)
        var changedDays: [String] = []
        for day in Set(oldDays.keys).union(newDays.keys).sorted() where oldDays[day] != newDays[day] {
            let a = oldDays[day]?.components(separatedBy: " "), b = newDays[day]?.components(separatedBy: " ")
            guard let a, let b else {
                changedDays.append("\(day): only \(a == nil ? "after" : "before")")
                described(oldDays[day].map { [$0] } ?? [], newDays[day].map { [$0] } ?? [])
                continue
            }
            let was = counts(a), now = counts(b)
            var keys = now.map { $0.0 }
            keys += was.map { $0.0 }.filter { !keys.contains($0) }
            let changes = keys.compactMap { key -> String? in
                let x = was.first { $0.0 == key }?.1 ?? "none", y = now.first { $0.0 == key }?.1 ?? "none"
                return x == y ? nil : "\(key) \(x) -> \(y)"
            }
            if changes.isEmpty { continue }
            changedDays.append("\(day) \(b.count > 1 ? b[1] : ""): " + changes.joined(separator: ", "))
            described([oldDays[day]!], [newDays[day]!])
        }

        let beatsGone = minus(old.rows[.beats] ?? [], new.rows[.beats] ?? [])
        let beatsCame = minus(new.rows[.beats] ?? [], old.rows[.beats] ?? [])
        let dated = (beatsGone + beatsCame).map { String($0.prefix(10)) }.filter(isDay) + changedDays.map { String($0.prefix(10)) }
        if let first = dated.min() {
            let row = (newDays[first] ?? oldDays[first])?.components(separatedBy: " ")
            let weekday = row.map { $0.count > 1 ? " " + $0[1] : "" } ?? ""
            out.append("first day that differs: \(first)\(weekday)")
        }
        out += changedDays

        // Characters and places: the same name on both sides is a change, not one removed and one added.
        var gone = minus(old.rows[.entities] ?? [], new.rows[.entities] ?? []).filter { entity($0) != nil }
        var came = minus(new.rows[.entities] ?? [], old.rows[.entities] ?? []).filter { entity($0) != nil }
        described(gone, came)
        var changed: [String] = []
        var i = 0
        while i < gone.count {
            let a = entity(gone[i])!
            guard let j = came.firstIndex(where: { entity($0)!.name == a.name }) else { i += 1; continue }
            let b = entity(came[j])!
            let fields = zip(a.fields, b.fields).filter { $0.0.1 != $0.1.1 }.map { $0.0.0 }
            changed.append("~ \(a.name): \(fields.joined(separator: ", "))")
            gone.remove(at: i); came.remove(at: j)
        }
        let person = { (row: String) -> Item in
            let e = entity(row)!
            return Item(short: "\(e.name) (\(e.fields[0].1) \(e.fields[1].1))", full: row)
        }
        out += kind("characters and places", gone.map(person), came.map(person), changed: changed)

        func rowKind(_ title: String, _ section: Section, _ item: (String) -> Item) {
            let a = minus(old.rows[section] ?? [], new.rows[section] ?? [])
            let b = minus(new.rows[section] ?? [], old.rows[section] ?? [])
            described(a, b)
            out.append(contentsOf: kind(title, a.map(item), b.map(item)))
        }
        rowKind("sayings", .gists) { row in
            let text = between(row, " [", "]"), who = row.components(separatedBy: " at=")[0].components(separatedBy: " ").dropLast().joined(separator: " ")
            if text.isEmpty { return Item(short: row, full: row) }
            let saying = "\"\(text)\"" + (who.isEmpty || who == "-" ? "" : " about \(who)")
            return Item(short: saying, full: "\(saying), \(between(row, " at=", " [")) (\(row.components(separatedBy: " at=")[0].components(separatedBy: " ").last ?? ""))")
        }
        rowKind("plot seeds", .plants) { Item(short: $0, full: $0) }
        rowKind("beats", .beats) { row in
            let parts = row.components(separatedBy: " | "), head = parts[0].components(separatedBy: " ")
            guard parts.count > 1, head.count > 5 else { return Item(short: row, full: row) }
            return Item(short: "\(head[0]) \(head[2]) \(head[4]) \(head[head.count - 2]): \(parts[1])", full: row)
        }
        rowKind("currents", .currents) { Item(short: $0, full: $0) }

        var other = max(oldOther.count, newOther.count)
        // Nothing described and no row added or removed: the same rows in another order.
        if out.isEmpty && other == 0 {
            let a = old.all, b = new.all
            other = zip(a, b).filter { $0.0 != $0.1 }.count + abs(a.count - b.count)
        }
        if other > 0 { out.append("other lines changed: \(other)") }
        return out
    }

    /// The `key=value` columns of a day row.
    private static func counts(_ row: [String]) -> [(String, String)] {
        row.compactMap { part in
            let kv = part.components(separatedBy: "=")
            return kv.count == 2 ? (kv[0], kv[1]) : nil
        }
    }

    private static func kind(_ title: String, _ gone: [Item], _ came: [Item], changed: [String] = []) -> [String] {
        let totals = [(came.count, "added"), (gone.count, "removed"), (changed.count, "changed")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        if totals.isEmpty { return [] }
        let alike = Set(gone.map { $0.short }).intersection(came.map { $0.short })
        let text = { (i: Item) in alike.contains(i.short) ? i.full : i.short }
        let groups = [gone.map { "- " + text($0) }, came.map { "+ " + text($0) }, changed]
        // The cap is dealt out one item at a time, so a long list of one group never hides another.
        var take = [0, 0, 0], left = itemCap
        while left > 0, let g = groups.indices.filter({ take[$0] < groups[$0].count }).min(by: { (take[$0], $0) < (take[$1], $1) }) { take[g] += 1; left -= 1 }
        var out = ["\(title): " + totals.joined(separator: ", ")]
        for g in groups.indices { out += groups[g].prefix(take[g]) }
        let hidden = groups.reduce(0) { $0 + $1.count } - take.reduce(0, +)
        if hidden > 0 { out.append("... and \(hidden) more") }
        return out
    }
}
