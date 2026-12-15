// Signals: anonymous, transient facts about the player's side (docs/design/story-engine.md 2.7). A signal carries a kind, a
// source kind, a count and a time, and nothing else: no string field exists, so no name, id or text can travel in one.
// `SessionSignals.derive` reads two live record sets and says what changed between them; session tokens are only used to
// match a record to its earlier self and never leave the function.

import Foundation

public enum SignalKind: String, CaseIterable {
    case arrived, left, returned, busyStretch, quiet, lateNight, longAbsence, together, projectShift, connector
}

/// Where a signal came from, as a kind only.
public enum SourceKind: String, CaseIterable {
    case sessions, workday, slack
}

public struct Signal: Equatable {
    public let kind: SignalKind
    public let source: SourceKind
    public let count: Int
    public let at: Date
    public init(kind: SignalKind, source: SourceKind, count: Int, at: Date) {
        self.kind = kind
        self.source = source
        self.count = max(0, count)
        self.at = at
    }
}

public enum SessionSignals {
    /// A session back after at least this long away has "returned" (otherwise it is a first arrival).
    public static let returnGap: TimeInterval = 30 * 60
    /// A session back after at least this long away also raises `longAbsence`.
    public static let longAbsenceGap: TimeInterval = 4 * 3600
    /// Late night: from this hour (inclusive) to `lateNightEnd` (exclusive), wrapping midnight.
    public static let lateNightStart = 23
    public static let lateNightEnd = 5
    /// Sessions live at once that count as together.
    public static let togetherMin = 2

    /// What changed between two live record sets, as signals sorted by kind, then source, count and time. Only edges are
    /// reported (a set that stays the same gives nothing), so a stream of identical writes is quiet. A record counts as live
    /// when it is current at `now` and not hidden.
    public static func derive(prev: [String: LiveRecord], next: [String: LiveRecord], now: Date, calendar: Calendar) -> [Signal] {
        // The earlier set is judged at the time of its newest write, the later one at `now`.
        let prevNow = Date(timeIntervalSince1970: (prev.values.map(\.at).max() ?? 0) / 1000)
        func live(_ set: [String: LiveRecord], at: Date) -> [String: LiveRecord] { set.filter { $0.value.isCurrent(now: at) && !$0.value.hidden } }
        let before = live(prev, at: prevNow), after = live(next, at: now)
        var out: [Signal] = []
        func add(_ kind: SignalKind, _ count: Int) { if count > 0 { out.append(Signal(kind: kind, source: .sessions, count: count, at: now)) } }

        // Sessions that are new to the live set, or came back: a record at least `returnGap` after its own earlier one is a return.
        var fresh = 0, back = 0, farBack = 0
        for (token, record) in after {
            if let old = prev[token], record.at > old.at {
                let gap = (record.at - old.at) / 1000
                if gap >= returnGap { back += 1; if gap >= longAbsenceGap { farBack += 1 }; continue }
            }
            if before[token] == nil { fresh += 1 }
        }
        add(.arrived, before.isEmpty ? fresh : 0)
        add(.returned, back)
        add(.longAbsence, farBack)
        if before.count > 0 && after.isEmpty { add(.left, before.count) }
        if after.count >= togetherMin && before.count < togetherMin { add(.together, after.count) }

        let hour = calendar.component(.hour, from: now)
        let night = hour >= lateNightStart || hour < lateNightEnd
        if night { add(.lateNight, fresh + back) }

        var busyUp = 0, busyDown = 0, shifted = 0
        for (token, record) in after {
            guard let old = before[token] else { continue }
            if record.busy && !old.busy { busyUp += 1 }
            if !record.busy && old.busy { busyDown += 1 }
            if let a = old.area, let b = record.area, a != b { shifted += 1 }
        }
        add(.busyStretch, busyUp)
        if !after.isEmpty && busyDown > 0 && !after.values.contains(where: \.busy) { add(.quiet, busyDown) }
        add(.projectShift, shifted)

        let order = Dictionary(uniqueKeysWithValues: SignalKind.allCases.enumerated().map { ($1, $0) })
        return out.sorted { (order[$0.kind] ?? 0, $0.count) < (order[$1.kind] ?? 0, $1.count) }
    }
}
