// The lead session: whose record he acts out at home. And what makes a record busy or worth a call.

import Foundation

public func isBusy(_ r: LiveRecord) -> Bool { r.busy || r.pose != "none" }
public func isSomething(_ r: LiveRecord) -> Bool { r.event != nil || r.truck != nil || r.visit != nil }
public func isActive(_ r: LiveRecord) -> Bool { isBusy(r) || isSomething(r) }

/// How much newer (ms) another record must be to take the lead from an idle one.
public let leadSwitchMs = 2000.0

/// The session whose record the one Jeb acts out at home. Busy records (or a tool pose) rank first, then the latest
/// `at`, then the larger token. The current lead stays while it is busy or inside 8 s of its line (isTalking); after
/// that another takes over only if it is busier, or its `at` is newer by 2 s.
public func pickLead(_ shown: [String: LiveRecord], current: String?, now: Date) -> String? {
    func active(_ r: LiveRecord) -> Bool { r.busy || r.pose != "none" }
    func ranks(_ a: (String, LiveRecord), over b: (String, LiveRecord)) -> Bool {
        (active(a.1) ? 1 : 0, a.1.at, a.0) > (active(b.1) ? 1 : 0, b.1.at, b.0)
    }
    guard var best = shown.first.map({ ($0.key, $0.value) }) else { return nil }
    for e in shown where ranks((e.key, e.value), over: best) { best = (e.key, e.value) }
    guard let current, let cur = shown[current] else { return best.0 }
    if cur.busy || cur.isTalking(now: now) { return current }
    if best.0 == current { return current }
    return (active(best.1) && !active(cur)) || best.1.at >= cur.at + leadSwitchMs ? best.0 : current
}
