// The real Slack name source (docs/design/connectors.md, 3.18): "Load Slack names" is a lasting setting (flags.json `slackNames`). While it
// is on, the app holds one P-256 key per run (memory only) and keeps a signal in flags.json, `slackLoad` {k, kid, lr, pub, q, seq, until, v, w}:
// `lr` is the list load it waits for (0 none), `k`/`q`/`seq` the latest search, `until` an app-alive lease (now + 15 minutes, renewed when less
// than ten minutes remain), `w` 1 while the picker window is open. The plugin answers in sealed `slackdir:<token>` records, which the app
// opens here (v2 plaintext, SlackDir.swift) and acknowledges by clearing `lr` / `k` and `q`, so the plugin empties its record. Turning
// loading off removes `slackLoad` first, then drops the key, so no record can be opened any more; launch removes what an earlier run (or an
// earlier collecting version, with its `slackCollect` and slackdir-key.json) left behind. There is no key file any more.
// Names exist in plaintext only in the app's memory. Foundation and CryptoKit, plus SlackDir.swift, SlackWhitelist.swift, JebLines.swift
// (AppFlags) and writePrivate (World.swift).

import CryptoKit
import Foundation

enum SlackHarvestLimits {
    static let atPast: TimeInterval = 600          // a record older than this is not opened
    static let atFuture: TimeInterval = 300
    static let lease: TimeInterval = 900           // `until` is this far ahead of the last write
    static let renewBelow: TimeInterval = 600      // and is rewritten when less than this remains
    static let leaseTick: TimeInterval = 60        // how often the app looks at the lease
    /// The file an earlier version kept the public key in (removed at launch; never written now).
    static let oldKeyFile = "slackdir-key.json"
}

func appFlagsPath(home: String) -> String { home + "/flags.json" }

/// Reads flags.json, lets `change` edit the raw dictionary (unknown keys and creativeDrops stay), and writes it back at 0600 when
/// `change` says something changed. A missing or unreadable file is left alone unless `create`.
@discardableResult
func updateAppFlagsRaw(home: String, create: Bool, _ change: (inout [String: Any]) -> Bool) -> Bool {
    let path = appFlagsPath(home: home)
    let data = FileManager.default.contents(atPath: path)
    if data == nil && !create { return false }
    var raw = AppFlags.decode(data).raw
    guard change(&raw) else { return false }
    return writePrivate(path: path, data: Data((AppFlags.from(raw: raw).encode(over: raw) + "\n").utf8))
}

/// The "Load Slack names" setting: true on, false "Not now" or off. (Absent means never asked.)
func setSlackNamesFlag(home: String, _ on: Bool) {
    updateAppFlagsRaw(home: home, create: true) { raw in
        if (raw["slackNames"] as? NSNumber).map({ CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue == on }) == true { return false }
        raw["slackNames"] = on
        return true
    }
}

/// Launch: nothing is loading yet, so a `slackLoad` or `slackCollect` signal an earlier run left behind goes, and so does the old key file.
/// The setting itself is left as it is.
func cleanSlackLaunch(home: String) {
    updateAppFlagsRaw(home: home, create: false) { raw in
        let a = AppFlags.clearSlackLoad(&raw)
        let b = AppFlags.clearSlackCollect(&raw)
        return a || b
    }
    try? FileManager.default.removeItem(atPath: home + "/" + SlackHarvestLimits.oldKeyFile)
}

final class SlackStoreNames: SlackNameSource {
    private let home: String
    private let slices: () -> [String: Data]
    private let makeKey: () -> P256.KeyAgreement.PrivateKey
    private let makeKid: () -> String

    private var key: P256.KeyAgreement.PrivateKey?
    private var kid = ""
    private var until = 0
    /// The list load waited for (0 none), the search kind and text published ("" after an ack) and the numbers last used. The numbers
    /// start from the clock and only go up, so a later run's `lr` and `seq` never repeat or fall below an earlier run's.
    private var lr = 0, lrLast = 0
    private var k = "", q = ""
    private var seq = 0
    private var window = false
    /// The bytes last opened per token, so a slice that did not change is not opened again.
    private var seen: [String: Data] = [:]
    /// The tokens of the live Claude Code sessions: only their slices are opened (nil: every slice, as in tests).
    private let live: (() -> Set<String>)?
    private let log: (String) -> Void
    /// The first token to answer each request is the one that is listened to: the list load `lr` and the search `seq` it answered.
    private var listPin: (lr: Int, token: String)?
    private var searchPin: (seq: Int, token: String)?
    private var warnedTwoAnswers: Set<String> = []
    /// The `slackLoad` this run last wrote (or found already written), to notice a change made by anything else.
    private var published: [String: Any]?
    private var warnedChanged = false

    init(home: String, slices: @escaping () -> [String: Data],
         live: (() -> Set<String>)? = nil,
         log: @escaping (String) -> Void = { _ in },
         makeKey: @escaping () -> P256.KeyAgreement.PrivateKey = { P256.KeyAgreement.PrivateKey() },
         makeKid: @escaping () -> String = {
             var g = SystemRandomNumberGenerator()
             return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
         }) {
        self.home = home
        self.slices = slices
        self.live = live
        self.log = log
        self.makeKey = makeKey
        self.makeKid = makeKid
    }

    var isOn: Bool { key != nil }
    var isWaiting: Bool { lr > 0 }

    func turnOn(now: Date) {
        setSlackNamesFlag(home: home, true)
        start(now: now)
    }

    func turnOff() {
        // By hand: whatever signal is there goes, whoever wrote it.
        updateAppFlagsRaw(home: home, create: false) { AppFlags.clearSlackLoad(&$0) }
        stop()
        setSlackNamesFlag(home: home, false)
    }

    func start(now: Date) {
        stop()
        key = makeKey()
        kid = makeKid()
        until = Int(now.timeIntervalSince1970 + SlackHarvestLimits.lease)
        publish()
    }

    /// `slackLoad` goes first, then the private key, so a record left in the store can no longer be opened. Only this run's signal goes:
    /// on a hand-over the new instance has published its own before this one stops.
    func stop() {
        let mine = kid
        updateAppFlagsRaw(home: home, create: false) { raw in
            guard (raw["slackLoad"] as? [String: Any])?["kid"] as? String == mine else { return false }
            return AppFlags.clearSlackLoad(&raw)
        }
        key = nil
        kid = ""
        until = 0
        lr = 0
        k = ""
        q = ""
        seq = 0
        window = false
        seen = [:]
        listPin = nil
        searchPin = nil
        warnedTwoAnswers = []
        published = nil
        warnedChanged = false
    }

    /// The signal, written when what it says changed (the same bytes are not written twice).
    private func publish() {
        guard let key else { return }
        let pub = key.publicKey.x963Representation.base64EncodedString()
        updateAppFlagsRaw(home: home, create: true) { raw in
            var next = raw
            AppFlags.setSlackLoad(&next, k: k, kid: kid, lr: lr, pub: pub, q: q, seq: seq, until: until, w: window)
            published = next["slackLoad"] as? [String: Any]
            if let old = raw["slackLoad"] as? [String: Any], NSDictionary(dictionary: old).isEqual(to: next["slackLoad"] as? [String: Any] ?? [:]) { return false }
            raw = next
            return true
        }
    }

    /// Called on the lease timer. The signal is the app's alone: if the `slackLoad` on disk is not the one this run last wrote, it is
    /// written back (the change is logged once per run). Then the lease is renewed when less than ten minutes remain.
    func renew(now: Date) {
        guard key != nil else { return }
        if let published, !NSDictionary(dictionary: published).isEqual(to: diskLoad() ?? [:]) {
            if !warnedChanged {
                warnedChanged = true
                log("slack: load signal changed outside Jeb")
            }
            publish()
        }
        guard Double(until) - now.timeIntervalSince1970 < SlackHarvestLimits.renewBelow else { return }
        until = Int(now.timeIntervalSince1970 + SlackHarvestLimits.lease)
        publish()
    }

    @discardableResult
    func requestList(_ reason: SlackListReason, namesLoadedAt: Date?, busy: Bool, now: Date) -> Bool {
        guard key != nil, slackShouldRequestList(reason: reason, waiting: lr > 0, busy: busy, namesLoadedAt: namesLoadedAt, now: now) else { return false }
        lrLast = max(lrLast + 1, Int(now.timeIntervalSince1970))
        lr = lrLast
        publish()
        return true
    }

    /// Longest search text, in UTF-16 units (what the plugin's check counts).
    static let queryMax = SlackLoadLimits.queryMax

    static func normalizeQuery(_ raw: String) -> String { normalizeSlackQuery(raw) }

    /// A search: the text is normalized here; `seq` goes up only when the kind or the text changed from what is published (so the same text
    /// is not sent twice, but is sent again after its answer was acknowledged). A blank or too short text is ignored (nil).
    func search(kind: SlackSearchKind, q text: String, now: Date) -> Int? {
        guard key != nil else { return nil }
        let next = SlackStoreNames.normalizeQuery(text)
        guard !next.isEmpty else { return nil }
        if next == q && kind.rawValue == k { return seq }
        seq = max(seq + 1, Int(now.timeIntervalSince1970))
        k = kind.rawValue
        q = next
        publish()
        return seq
    }

    func ack(list: Bool, search: Bool) {
        guard key != nil else { return }
        if list { lr = 0 }
        if search { k = ""; q = "" }
        publish()
    }

    func setWindow(open: Bool) {
        guard key != nil, window != open else { return }
        window = open
        publish()
    }

    private func diskLoad() -> [String: Any]? {
        AppFlags.decode(FileManager.default.contents(atPath: appFlagsPath(home: home))).raw["slackLoad"] as? [String: Any]
    }

    func poll(now: Date) -> [SlackLoadUpdate] {
        guard let key else { return [] }
        var updates: [SlackLoadUpdate] = []
        let current = slices()
        seen = seen.filter { current[$0.key] != nil }
        let allowed = live?()
        for (token, bytes) in current.sorted(by: { $0.key < $1.key }) {
            if let allowed, !allowed.contains(token) { continue }
            if seen[token] == bytes { continue }
            seen[token] = bytes
            guard let payload = open(bytes, key: key, now: now) else { continue }
            var list = payload.listUpdate(waitingFor: lr)
            var search = k.isEmpty ? nil : SlackSearchKind(rawValue: k).flatMap { payload.searchUpdate(seq: seq, kind: $0) }
            if list != nil {
                if let pin = listPin, pin.lr == lr, pin.token != token { list = nil; noteTwoAnswers("list\(lr)") } else { listPin = (lr, token) }
            }
            if search != nil {
                if let pin = searchPin, pin.seq == seq, pin.token != token { search = nil; noteTwoAnswers("search\(seq)") } else { searchPin = (seq, token) }
            }
            if list != nil || search != nil { updates.append(SlackLoadUpdate(token: token, list: list, search: search)) }
        }
        return updates
    }

    private func noteTwoAnswers(_ request: String) {
        guard warnedTwoAnswers.insert(request).inserted else { return }
        log("slack: two answers for one request")
    }

    /// One sealed record: exactly the keys v, kid, at, epk, iv and ct, `v` 1, this run's `kid`, a recent `at`; then the seal is opened and the
    /// v2 plaintext re-checked.
    private func open(_ bytes: Data, key: P256.KeyAgreement.PrivateKey, now: Date) -> SlackLoadPayload? {
        guard let obj = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              Set(obj.keys) == ["v", "kid", "at", "epk", "iv", "ct"],
              let v = obj["v"] as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID(), v.doubleValue == 1,
              let rid = obj["kid"] as? String, rid == kid,
              let at = obj["at"] as? NSNumber, CFGetTypeID(at) != CFBooleanGetTypeID(),
              at.doubleValue == at.doubleValue.rounded(),
              at.doubleValue >= now.timeIntervalSince1970 - SlackHarvestLimits.atPast,
              at.doubleValue <= now.timeIntervalSince1970 + SlackHarvestLimits.atFuture,
              let epk = obj["epk"] as? String, let iv = obj["iv"] as? String, let ct = obj["ct"] as? String,
              ct.utf8.count <= SlackDirLimits.responseBytes * 2,
              let plain = openSlackDirPlaintext(epk: epk, iv: iv, ct: ct, reqId: rid, key: key) else { return nil }
        return slackLoadPayload(fromPlaintext: plain)
    }
}
