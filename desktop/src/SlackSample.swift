// Made-up Slack names for developing the Slack Whitelist without Slack (JEB_DEV=1 JEB_SLACK_SAMPLE=1, see slackSampleOn). Foundation only.
// Every ID and name here is obviously fake. It answers the same way the real source does: a list load reads a page and then finishes, a search
// finishes a little later with the sample names that contain the text. It writes no file and keeps no setting.

import Foundation

final class SampleSlackNames: SlackNameSource {
    static let channels: [SlackEntry] = [
        SlackEntry(id: "C0EXAMPLE01", name: "general-example"), SlackEntry(id: "C0EXAMPLE02", name: "random-example"),
        SlackEntry(id: "C0EXAMPLE03", name: "help-desk-example"), SlackEntry(id: "C0EXAMPLE04", name: "release-notes-example"),
        SlackEntry(id: "C0EXAMPLE05", name: "team-design-example"),
    ]
    static let others: [SlackEntry] = [SlackEntry(id: "C0EXAMPLE21", name: "design-crit-example"), SlackEntry(id: "C0EXAMPLE22", name: "design-systems-example")]
    static let people: [SlackEntry] = [
        SlackEntry(id: "U0EXAMPLE01", name: "Sample Person One"), SlackEntry(id: "U0EXAMPLE02", name: "Sample Person Two"),
        SlackEntry(id: "U0EXAMPLE03", name: "Sample Person Three"), SlackEntry(id: "U0EXAMPLE04", name: "Sample Person Four"),
    ]
    static let readingDelay: TimeInterval = 1
    static let doneDelay: TimeInterval = 4
    static let searchDelay: TimeInterval = 2

    private var on = false
    private var lr = 0, lrLast = 0, seq = 0
    private var requestedAt: Date?
    private var search: (kind: SlackSearchKind, q: String, at: Date)?
    private var answeredSearch = false

    var isOn: Bool { on }
    var isWaiting: Bool { lr > 0 }

    func turnOn(now: Date) { start(now: now) }
    func turnOff() { stop() }
    func start(now: Date) { on = true }
    func stop() { on = false; lr = 0; requestedAt = nil; search = nil }
    func renew(now: Date) {}
    func setWindow(open: Bool) {}

    func requestList(_ reason: SlackListReason, namesLoadedAt: Date?, busy: Bool, now: Date) -> Bool {
        guard on, slackShouldRequestList(reason: reason, waiting: lr > 0, busy: busy, namesLoadedAt: namesLoadedAt, now: now) else { return false }
        lrLast += 1
        lr = lrLast
        requestedAt = now
        return true
    }

    func search(kind: SlackSearchKind, q: String, now: Date) -> Int? {
        let text = normalizeSlackQuery(q)
        guard on, !text.isEmpty else { return nil }
        seq += 1
        search = (kind, text, now)
        answeredSearch = false
        return seq
    }

    func ack(list: Bool, search ack: Bool) {
        if list { lr = 0; requestedAt = nil }
        if ack { search = nil }
    }

    /// Each answer is delivered once: the first page at `readingDelay` after the request, the rest at `doneDelay`; a search at `searchDelay`.
    func poll(now: Date) -> [SlackLoadUpdate] {
        guard on else { return [] }
        var out: [SlackLoadUpdate] = []
        if let at = requestedAt, lr > 0 {
            let elapsed = now.timeIntervalSince(at)
            if elapsed >= SampleSlackNames.doneDelay {
                out.append(SlackLoadUpdate(token: "sample", list: SlackListUpdate(lr: lr, phase: .done, page: 2, more: false, channels: SampleSlackNames.channels), search: nil))
            } else if elapsed >= SampleSlackNames.readingDelay {
                out.append(SlackLoadUpdate(token: "sample", list: SlackListUpdate(lr: lr, phase: .reading, page: 1, more: false, channels: Array(SampleSlackNames.channels.prefix(3))), search: nil))
            }
        }
        if let s = search, !answeredSearch, now.timeIntervalSince(s.at) >= SampleSlackNames.searchDelay {
            answeredSearch = true
            let pool = s.kind == .users ? SampleSlackNames.people : SampleSlackNames.others
            let found = pool.filter { $0.name.localizedCaseInsensitiveContains(s.q) || $0.id.localizedCaseInsensitiveContains(s.q) }
            out.append(SlackLoadUpdate(token: "sample", list: nil, search: SlackSearchUpdate(seq: seq, kind: s.kind, phase: .done, found: found)))
        }
        return out
    }
}
