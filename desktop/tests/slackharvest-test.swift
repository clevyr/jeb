// Slack names source test, app side (docs/design/connectors.md, 3.18): the lasting setting and the slackLoad signal in flags.json (no key file any
// more), the lease, the list-load requests and their dedupe, the opening of the plugin's sealed v2 records, and the store slices.
// Plain swiftc; prints "ok" / "FAIL" rows. Arguments: a work folder and mod/tests/fixtures/slackdir-vector.ts. Run with TZ=UTC. Names and IDs are made up.
import CryptoKit
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
var failed = 0
func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
    if cond { print("ok    \(name)") } else { failed += 1; print("FAIL  \(name) \(detail())") }
}

let work = CommandLine.arguments[1]
let vectorPath = CommandLine.arguments[2]
let fm = FileManager.default

func vector() -> [String: Any]? {
    guard let src = fm.contents(atPath: vectorPath).flatMap({ String(data: $0, encoding: .utf8) }),
          let line = src.components(separatedBy: "\n").first(where: { $0.hasPrefix("export const SLACKDIR_VECTOR = String.raw`") && $0.hasSuffix("`") }),
          let open = line.firstIndex(of: "`") else { return nil }
    let json = String(line[line.index(after: open)..<line.index(before: line.endIndex)])
    return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
}
guard let v = vector(), let app = v["app"] as? [String: String], let exp = v["expected"] as? [String: String], let kid = v["reqId"] as? String,
      let appPrivate = (app["privateRaw"]).flatMap({ Data(base64Encoded: $0) }).flatMap({ try? P256.KeyAgreement.PrivateKey(rawRepresentation: $0) }) else {
    print("FAIL  vector could not be read \(vectorPath)"); exit(1)
}

func freshHome(_ name: String) -> String {
    let h = work + "/" + name
    try? fm.removeItem(atPath: h)
    try! fm.createDirectory(atPath: h, withIntermediateDirectories: true)
    return h
}
func json(_ o: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) }

/// A record as the plugin stores it, from the vector's own sealed bytes (their plaintext is the old v1 directory).
func vectorRecord(at: Int, kid: String = kid) -> [String: Any] {
    ["v": 1, "kid": kid, "at": at, "epk": exp["epk"]!, "iv": exp["iv"]!, "ct": exp["ct"]!]
}
/// A record sealed here (the same scheme the plugin's sealDirectory uses) for the app key `pub`, with a fresh one-off key.
func seal(_ plaintext: String, for pub: P256.KeyAgreement.PublicKey, kid: String, at: Int) -> [String: Any] {
    let mod = P256.KeyAgreement.PrivateKey()
    let secret = try! mod.sharedSecretFromKeyAgreement(with: pub)
    let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(kid.utf8), sharedInfo: Data(SlackDirLimits.hkdfInfo.utf8), outputByteCount: 32)
    let box = try! AES.GCM.seal(Data(plaintext.utf8), using: key)
    return ["v": 1, "kid": kid, "at": at, "epk": mod.publicKey.x963Representation.base64EncodedString(),
            "iv": Data(box.nonce).base64EncodedString(), "ct": (box.ciphertext + box.tag).base64EncodedString()]
}
func pairs(_ entries: [SlackEntry]) -> [String] { entries.map { "\($0.id)=\($0.name)" } }

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
let atNow = Int(t0.timeIntervalSince1970)

func source(_ home: String, _ slices: @escaping () -> [String: Data]) -> SlackStoreNames {
    SlackStoreNames(home: home, slices: slices, makeKey: { appPrivate }, makeKid: { kid })
}
func flagsPath(_ home: String) -> String { home + "/flags.json" }
func flagsDoc(_ home: String) -> [String: Any]? { fm.contents(atPath: flagsPath(home)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }
func mode(_ path: String) -> Int { (try? fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? 0 }
let pubB64 = appPrivate.publicKey.x963Representation.base64EncodedString()
func load(_ home: String) -> [String: Any]? { flagsDoc(home)?["slackLoad"] as? [String: Any] }
let oldKeyName = "slackdir-key.json"

/// A v2 plaintext for a list record.
func listPlain(lr: Int, _ lp: String = "reading", pg: Int = 1, more: Bool = false, chan: String = "[[\"C0EXAMPLE01\",\"general-example\"],[\"C0EXAMPLE02\",\"random-example\"]]", err: String? = nil) -> String {
    "{\"v\":2,\"lr\":\(lr),\"lp\":\"\(lp)\",\"pg\":\(pg),\"more\":\(more),\"chan\":\(chan),\"sq\":0" + (err.map { ",\"err\":\"\($0)\"" } ?? "") + "}"
}
func searchPlain(sq: Int, _ sk: String = "users", _ sp: String = "done", found: String = "[[\"U0EXAMPLE01\",\"Sample Person One\"]]") -> String {
    "{\"v\":2,\"lr\":0,\"sq\":\(sq),\"sk\":\"\(sk)\",\"sp\":\"\(sp)\",\"found\":\(found)}"
}
func sealed(_ plain: String, at: Int = atNow, kid k: String = kid) -> Data { json(seal(plain, for: appPrivate.publicKey, kid: k, at: at)) }

// HV1 poll opens a v2 list record, and only the load it waits for
do {
    let home = freshHome("hv1")
    var slices: [String: Data] = [:]
    let src = source(home) { slices }
    check("HV1 off gives nothing", src.poll(now: t0).isEmpty)
    src.start(now: t0)
    check("HV1 no slices gives nothing", src.poll(now: at(1)).isEmpty)
    slices["tok-1"] = sealed(listPlain(lr: atNow))
    check("HV1 no load asked for: a record for lr is not opened", src.poll(now: at(2)).isEmpty)
    check("HV1 the request goes out", src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: at(2)))
    slices["tok-1"] = sealed(listPlain(lr: atNow + 2))
    let got = src.poll(now: at(3))
    check("HV1 the record opens to its list update", got.count == 1 && got[0].token == "tok-1" && got[0].list?.lr == atNow + 2 && got[0].list?.phase == .reading && got[0].list?.page == 1
        && pairs(got[0].list?.channels ?? []) == ["C0EXAMPLE01=general-example", "C0EXAMPLE02=random-example"] && got[0].search == nil, "\(got)")
    check("HV1 the same bytes are opened once", src.poll(now: at(4)).isEmpty)
    slices["tok-1"] = sealed(listPlain(lr: atNow + 1))
    check("HV1 a record for another lr is dropped", src.poll(now: at(5)).isEmpty)
    slices["tok-1"] = sealed(listPlain(lr: atNow + 2, "done", pg: 3, more: true))
    let fin = src.poll(now: at(6))
    check("HV1 done with more", fin.first?.list?.phase == .done && fin.first?.list?.more == true && fin.first?.list?.page == 3)
    src.stop()
}

// HV2 the vector's record: the envelope opens, the v1 plaintext is not a v2 record
do {
    let home = freshHome("hv2")
    let slices: [String: Data] = ["tok": json(vectorRecord(at: atNow))]
    let src = source(home) { slices }
    src.start(now: t0)
    _ = src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: t0)
    check("HV2 the vector's v1 directory is not opened as names", src.poll(now: at(1)).isEmpty)
    let plain = openSlackDirPlaintext(epk: exp["epk"]!, iv: exp["iv"]!, ct: exp["ct"]!, reqId: kid, key: appPrivate)
    check("HV2 but its envelope does open with the app's key", plain != nil)
    src.stop()
}

// HV3 refusals
do {
    let home = freshHome("hv3")
    var slices: [String: Data] = [:]
    let src = source(home) { slices }
    src.start(now: t0)
    _ = src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: t0)
    let lr = atNow
    func rec(_ k: String = kid, at a: Int = atNow) -> [String: Any] { seal(listPlain(lr: lr), for: appPrivate.publicKey, kid: k, at: a) }
    func poll(_ r: [String: Any]) -> [SlackLoadUpdate] { slices = ["tok": json(r)]; return src.poll(now: at(1)) }
    check("HV3 wrong kid", poll(rec("ffeeddccbbaa99887766554433221100")).isEmpty)
    var flipped = rec(); var ct = Data(base64Encoded: flipped["ct"] as! String)!; ct[3] ^= 1; flipped["ct"] = ct.base64EncodedString()
    check("HV3 flipped byte", poll(flipped).isEmpty)
    var extra = rec(); extra["more"] = 1
    check("HV3 extra key", poll(extra).isEmpty)
    var missing = rec(); missing["iv"] = nil
    check("HV3 missing key", poll(missing).isEmpty)
    var v2 = rec(); v2["v"] = 2
    check("HV3 envelope v is not 1", poll(v2).isEmpty)
    check("HV3 stale at", poll(rec(at: atNow - 601)).isEmpty)
    check("HV3 at too far ahead", poll(rec(at: atNow + 302)).isEmpty)
    var huge = rec(); huge["ct"] = String(repeating: "A", count: (512 << 10) + 4)
    check("HV3 oversize", poll(huge).isEmpty)
    var text = rec(); text["at"] = "1800000000"
    check("HV3 at not a number", poll(text).isEmpty)
    check("HV3 a v1 plaintext in a good envelope", poll(seal("{\"v\":1,\"channels\":[],\"people\":[],\"more\":false}", for: appPrivate.publicKey, kid: kid, at: atNow)).isEmpty)
    check("HV3 an unknown plaintext key", poll(seal("{\"v\":2,\"lr\":\(lr),\"sq\":0,\"names\":[]}", for: appPrivate.publicKey, kid: kid, at: atNow)).isEmpty)
    check("HV3 a good record opens", poll(rec()).count == 1)
    slices = [:]
    _ = src.poll(now: at(4))
    slices = ["tok": json(rec())]
    check("HV3 a slice that went away and came back is opened again", src.poll(now: at(5)).count == 1)
    src.stop()
}

// HV4 after stop
do {
    let home = freshHome("hv4")
    var slices: [String: Data] = [:]
    let src = source(home) { slices }
    src.start(now: t0)
    _ = src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: t0)
    slices = ["tok": sealed(listPlain(lr: atNow))]
    check("HV4 opens while on", src.poll(now: at(1)).count == 1)
    src.stop()
    check("HV4 stopped gives nothing with slices present", src.poll(now: at(2)).isEmpty)
    // a new run has a new key: the old record no longer opens
    let second = SlackStoreNames(home: home, slices: { slices }, makeKey: { P256.KeyAgreement.PrivateKey() }, makeKid: { kid })
    second.start(now: at(10))
    _ = second.requestList(.appStart, namesLoadedAt: nil, busy: false, now: at(10))
    check("HV4 a new key opens nothing of the old record", second.poll(now: at(11)).isEmpty)
    second.stop()
}

// HV4b a hand-over: the new instance publishes before the old one stops
do {
    let home = freshHome("hv4b")
    let newKid = "ffeeddccbbaa99887766554433221100"
    let old = source(home) { [:] }
    old.turnOn(now: t0)
    let new = SlackStoreNames(home: home, slices: { [:] }, makeKey: { P256.KeyAgreement.PrivateKey() }, makeKid: { newKid })
    new.start(now: at(10))
    check("HV4b the new run's signal is out", load(home)?["kid"] as? String == newKid)
    old.stop()
    check("HV4b the old run's stop leaves the new run's signal", load(home)?["kid"] as? String == newKid, "\(load(home) ?? [:])")
    new.stop()
    check("HV4b a run's stop clears its own signal", load(home) == nil && flagsDoc(home)?["slackNames"] as? Bool == true)
    // turned off by hand, the signal goes whoever wrote it
    old.start(now: at(20))
    new.start(now: at(30))
    old.turnOff()
    check("HV4b turning it off clears the signal", load(home) == nil && flagsDoc(home)?["slackNames"] as? Bool == false, "\(load(home) ?? [:])")
    new.stop()
}

// HV5 token-shaped names, DMs and other bad entries
do {
    let home = freshHome("hv5")
    let plain = listPlain(lr: atNow, "done", chan: "[[\"C0EXAMPLE01\",\"ok-name\"],[\"C0EXAMPLE02\",\"xoxb-123-abc\"],[\"D0EXAMPLE03\",\"a dm\"],[\"U0EXAMPLE01\",\"a person\"]]")
    let slices: [String: Data] = ["tok": sealed(plain)]
    let src = source(home) { slices }
    src.start(now: t0)
    _ = src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: t0)
    check("HV5 token-shaped names, DMs and people dropped from the channel list", pairs(src.poll(now: at(1)).first?.list?.channels ?? []) == ["C0EXAMPLE01=ok-name"])
    src.stop()
}

// HV6 the store keeps slackdir slices
do {
    func value(_ n: Int) -> String { "\"" + String(repeating: "a", count: n - 2) + "\"" }
    var parts = ["\"farm\":{}", "\"slackdir:good\":\(value(64 << 10))", "\"slackdir:over\":\(value((64 << 10) + 1))", "\"slackdir:BAD TOKEN\":\"x\"",
                 "\"slackdir:\":\"x\"", "\"slackdirx:other\":\"x\"", "\"live:abc\":{}"]
    var s = storeSlices(Data(("{" + parts.joined(separator: ",") + "}").utf8))
    check("HV6 64 KiB kept, over it and bad tokens ignored", s?.slackdir.keys.sorted() == ["good"] && s?.slackdir["good"]?.count == 64 << 10, "\(String(describing: s?.slackdir.keys.sorted()))")
    check("HV6 other keys still read", s?.farm != nil && s?.live.keys.sorted() == ["abc"])
    parts = (0..<12).map { "\"slackdir:t\($0)\":\"x\"" }
    s = storeSlices(Data(("{" + parts.joined(separator: ",") + "}").utf8))
    check("HV6 at most 8 records", s?.slackdir.count == StoreLimits.slackdirRecords && StoreLimits.slackdirRecords == 8 && StoreLimits.slackdirBytes == 64 << 10, "\(String(describing: s?.slackdir.count))")
    check("HV6 none by default", storeSlices(Data("{}".utf8))?.slackdir.isEmpty == true)
    // The `story` ring (chunk 3.9): read as bytes, a value over 16384 bytes skipped and never decoded.
    let ring = "{\"ring\":[],\"v\":1}"
    s = storeSlices(Data("{\"story\":\(ring),\"farm\":{}}".utf8))
    check("HV6 the story slice is read as its bytes", s?.story == Data(ring.utf8) && s?.farm != nil, "\(String(describing: s?.story))")
    func storyValue(_ bytes: Int) -> String { "\"" + String(repeating: "a", count: bytes - 2) + "\"" }
    check("HV6 a story value at the cap is kept", storeSlices(Data("{\"story\":\(storyValue(STORY_RING_MAX_BYTES))}".utf8))?.story?.count == STORY_RING_MAX_BYTES)
    let over = storeSlices(Data("{\"story\":\(storyValue(STORY_RING_MAX_BYTES + 1)),\"farm\":{}}".utf8))
    check("HV6 a story value one byte over is skipped, the rest still read", over != nil && over?.story == nil && over?.farm != nil)
    check("HV6 no story by default, and a similar key is not the story", storeSlices(Data("{\"storyx\":1,\"story:a\":2}".utf8))?.story == nil && STORY_RING_MAX_BYTES == 16384)
}

// HV7 the setting and the signal in flags.json: turn on, off, quit, launch cleanup
do {
    let home = freshHome("hv7")
    try! Data("{\"creativeDrops\":false,\"later\":7}\n".utf8).write(to: URL(fileURLWithPath: flagsPath(home)))
    let src = source(home) { [:] }
    src.turnOn(now: t0)
    let c = load(home)
    check("HV7 turn on writes slackNames true", flagsDoc(home)?["slackNames"] as? Bool == true)
    check("HV7 and slackLoad with exactly its nine keys", Set(c?.keys.map { $0 } ?? []) == ["k", "kid", "lr", "pub", "q", "seq", "until", "v", "w"], "\(String(describing: c))")
    check("HV7 its values at the start", c?["k"] as? String == "" && c?["q"] as? String == "" && c?["lr"] as? Int == 0 && c?["seq"] as? Int == 0 && c?["w"] as? Int == 0 && c?["v"] as? Int == 1
          && c?["kid"] as? String == kid && c?["pub"] as? String == pubB64 && c?["until"] as? Int == atNow + 900, "\(String(describing: c))")
    check("HV7 creativeDrops and unknown keys kept", flagsDoc(home)?["creativeDrops"] as? Bool == false && flagsDoc(home)?["later"] as? Int == 7)
    check("HV7 mode 0600, under 4096 bytes", mode(flagsPath(home)) == 0o600 && (fm.contents(atPath: flagsPath(home))?.count ?? 9999) < AppFlags.maxBytes, String(mode(flagsPath(home)), radix: 8))
    check("HV7 there is no key file", !fm.fileExists(atPath: home + "/" + oldKeyName))
    check("HV7 on", src.isOn)
    src.turnOff()
    check("HV7 off removes slackLoad and sets false", load(home) == nil && flagsDoc(home)?["slackNames"] as? Bool == false)
    check("HV7 off keeps creativeDrops and unknown keys", flagsDoc(home)?["creativeDrops"] as? Bool == false && flagsDoc(home)?["later"] as? Int == 7)
    check("HV7 off: not on, nothing opens, no request", !src.isOn && src.poll(now: at(1)).isEmpty && !src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: at(1)))
    check("HV7 off is safe twice", { src.turnOff(); return true }())
    // quit (tearDown): the signal goes, the setting stays on
    src.turnOn(now: at(100))
    src.stop()
    check("HV7 quit clears slackLoad only; the setting stays true", load(home) == nil && flagsDoc(home)?["slackNames"] as? Bool == true && flagsDoc(home)?["later"] as? Int == 7)
    // the setting already on at launch
    src.start(now: at(200))
    check("HV7 start writes slackLoad without touching the setting", load(home) != nil && flagsDoc(home)?["slackNames"] as? Bool == true)
    // launch cleanup removes the old signal, the new one and the old key file
    var doc = flagsDoc(home)!
    doc["slackCollect"] = ["v": 1, "kid": kid, "pub": pubB64, "until": atNow, "seq": 0, "q": ""]
    try! JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys]).write(to: URL(fileURLWithPath: flagsPath(home)))
    try! Data("old".utf8).write(to: URL(fileURLWithPath: home + "/" + oldKeyName))
    cleanSlackLaunch(home: home)
    let after = flagsDoc(home)
    check("HV7 launch cleanup removes slackCollect, slackLoad and the key file, keeps the rest", after?["slackCollect"] == nil && after?["slackLoad"] == nil && !fm.fileExists(atPath: home + "/" + oldKeyName)
          && after?["later"] as? Int == 7 && after?["slackNames"] as? Bool == true && after?["creativeDrops"] as? Bool == false, "\(String(describing: after))")
    // not now: false, no signal
    let bare = freshHome("hv7b")
    cleanSlackLaunch(home: bare)
    check("HV7 cleanup does not create flags.json", !fm.fileExists(atPath: flagsPath(bare)))
    setSlackNamesFlag(home: bare, false)
    check("HV7 not now writes false at 0600 and no signal", flagsDoc(bare)?["slackNames"] as? Bool == false && load(bare) == nil && mode(flagsPath(bare)) == 0o600 && flagsDoc(bare)?["creativeDrops"] as? Bool == true)
    // a malformed file is left alone by cleanup and by stop
    try! Data("sentinel".utf8).write(to: URL(fileURLWithPath: flagsPath(bare)))
    cleanSlackLaunch(home: bare)
    let idle = source(bare) { [:] }
    idle.stop()
    check("HV7 cleanup and stop leave a malformed file alone", fm.contents(atPath: flagsPath(bare)) == Data("sentinel".utf8))
}

// HV8 the search, the acknowledgement and the window flag
do {
    let home = freshHome("hv8")
    let src = source(home) { [:] }
    check("HV8 search before start is nothing", src.search(kind: .users, q: "alice", now: t0) == nil && flagsDoc(home) == nil)
    src.start(now: t0)
    func k() -> String? { load(home)?["k"] as? String }
    func q() -> String? { load(home)?["q"] as? String }
    func seq() -> Int? { load(home)?["seq"] as? Int }
    check("HV8 under 3 characters: no search, seq 0", src.search(kind: .users, q: "al", now: at(1)) == nil && q() == "" && seq() == 0)
    let s1 = src.search(kind: .users, q: "  alice  ", now: at(2))
    check("HV8 trimmed, kind and text published, seq from the clock", s1 == atNow + 2 && k() == "users" && q() == "alice" && seq() == atNow + 2, "\(String(describing: s1))")
    check("HV8 the same text again: seq stays", src.search(kind: .users, q: "alice", now: at(3)) == s1 && src.search(kind: .users, q: "\n alice\t", now: at(3)) == s1 && seq() == atNow + 2)
    let s2 = src.search(kind: .users, q: "alic", now: at(4))
    check("HV8 a new text bumps seq", s2 == atNow + 4 && q() == "alic")
    let s3 = src.search(kind: .channels, q: "alic", now: at(4))
    check("HV8 the same text for the other kind is a new search, still going up", s3 == atNow + 5 && k() == "channels", "\(String(describing: s3))")
    let before = fm.contents(atPath: flagsPath(home))
    check("HV8 blank or short text after a real one writes nothing", src.search(kind: .users, q: "", now: at(6)) == nil && src.search(kind: .users, q: "   ", now: at(6)) == nil && fm.contents(atPath: flagsPath(home)) == before)
    _ = src.search(kind: .users, q: String(repeating: "x", count: 100), now: at(7))
    check("HV8 cut to 64", q() == String(repeating: "x", count: 64))
    _ = src.search(kind: .users, q: String(repeating: "😀", count: 40), now: at(8))
    check("HV8 the cut is 64 UTF-16 units, no split scalar", q() == String(repeating: "😀", count: 32), "\(String(describing: q()?.utf16.count))")
    check("HV8 normalizeQuery: spaces inside kept, ends trimmed; three spaces empty", SlackStoreNames.normalizeQuery("  ann lee ") == "ann lee" && SlackStoreNames.normalizeQuery("   ") == "")
    check("HV8 the file stays under 700 bytes at the longest q", (fm.contents(atPath: flagsPath(home))?.count ?? 9999) < 700)
    // ack clears the search, then the same text is a new search
    let seqBefore = seq()
    src.ack(list: false, search: true)
    check("HV8 ack clears k and q, keeps seq", k() == "" && q() == "" && seq() == seqBefore)
    check("HV8 the same text after an ack is a new search", { let n = src.search(kind: .users, q: String(repeating: "😀", count: 40), now: at(9)); return n != nil && n! > seqBefore! }())
    // requests, ack of the list
    check("HV8 requestList sets lr from the clock", src.requestList(.refresh, namesLoadedAt: nil, busy: false, now: at(10)) && load(home)?["lr"] as? Int == atNow + 10 && src.isWaiting)
    src.ack(list: true, search: false)
    check("HV8 ack clears lr only: the search stays", load(home)?["lr"] as? Int == 0 && !src.isWaiting && q() == String(repeating: "😀", count: 32))
    check("HV8 lr never repeats or falls, even in the same second", { _ = src.requestList(.refresh, namesLoadedAt: nil, busy: false, now: at(10)); return load(home)?["lr"] as? Int == atNow + 11 }())
    // the window flag
    check("HV8 w is 0 at first", load(home)?["w"] as? Int == 0)
    src.setWindow(open: true)
    check("HV8 w flips to 1", load(home)?["w"] as? Int == 1)
    src.setWindow(open: false)
    check("HV8 and back to 0", load(home)?["w"] as? Int == 0)
    check("HV8 creativeDrops kept through all of it", flagsDoc(home)?["creativeDrops"] as? Bool == true)
    src.stop()
    check("HV8 search and ack after stop write nothing", { src.ack(list: true, search: true); src.setWindow(open: true); return src.search(kind: .users, q: "alice", now: at(200)) == nil && load(home) == nil }())
    src.start(now: at(300))
    check("HV8 a new run starts at seq 0, lr 0, q empty", seq() == 0 && load(home)?["lr"] as? Int == 0 && q() == "")
    src.stop()
}

// HV9 opening v2 records: list replace by lr, found by seq
do {
    let home = freshHome("hv9")
    var slices: [String: Data] = [:]
    let src = source(home) { slices }
    src.start(now: t0)
    _ = src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: t0)
    let lr = atNow
    let s1 = src.search(kind: .users, q: "sam", now: at(1))!
    // a search record for the current seq
    slices["a"] = sealed(searchPlain(sq: s1))
    var got = src.poll(now: at(2))
    check("HV9 a search record answers its seq and kind", got.count == 1 && got[0].search?.seq == s1 && got[0].search?.kind == .users && got[0].search?.phase == .done && pairs(got[0].search?.found ?? []) == ["U0EXAMPLE01=Sample Person One"] && got[0].list == nil, "\(got)")
    slices["a"] = sealed(searchPlain(sq: s1 - 1))
    check("HV9 an older seq is dropped", src.poll(now: at(3)).isEmpty)
    slices["a"] = sealed(searchPlain(sq: s1, "channels"))
    check("HV9 the wrong kind is dropped", src.poll(now: at(4)).isEmpty)
    let s2 = src.search(kind: .users, q: "samuel", now: at(5))!
    slices["a"] = sealed(searchPlain(sq: s1))
    check("HV9 after a newer search, the old seq's record is dropped", s2 > s1 && src.poll(now: at(6)).isEmpty)
    slices["a"] = sealed(searchPlain(sq: s2, "users", "searching", found: "[]"))
    check("HV9 searching", src.poll(now: at(7)).first?.search?.phase == .searching)
    slices["a"] = sealed(searchPlain(sq: s2, "users", "error", found: "[]").replacingOccurrences(of: "\"found\":[]", with: "\"found\":[],\"err\":\"busy\""))
    check("HV9 a search error carries its kind", src.poll(now: at(8)).first?.search?.err == .busy)
    // one record answering both
    slices["a"] = sealed("{\"v\":2,\"lr\":\(lr),\"lp\":\"done\",\"pg\":1,\"more\":false,\"chan\":[[\"C0EXAMPLE01\",\"general-example\"]],\"sq\":\(s2),\"sk\":\"users\",\"sp\":\"done\",\"found\":[[\"U0EXAMPLE02\",\"Sample Person Two\"]]}")
    got = src.poll(now: at(9))
    check("HV9 one record can answer the list and the search", got.first?.list?.phase == .done && got.first?.search?.phase == .done)
    // after the acks, the old numbers answer nothing
    src.ack(list: true, search: true)
    slices["a"] = sealed(listPlain(lr: lr, "done"))
    check("HV9 after the ack an old lr answers nothing", src.poll(now: at(10)).isEmpty)
    slices["b"] = sealed("{\"v\":2,\"lr\":0,\"sq\":0}")
    check("HV9 the empty ack record answers nothing", src.poll(now: at(11)).isEmpty)
    src.stop()
}

// HV10 requestList dedupe
do {
    let home = freshHome("hv10")
    let src = source(home) { [:] }
    check("HV10 off: no request", !src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: t0))
    src.start(now: t0)
    check("HV10 app start with no names asks (no session needed: it waits)", src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: t0) && src.isWaiting)
    let lr1 = load(home)?["lr"] as? Int
    check("HV10 a session starting while it waits: nothing", !src.requestList(.sessionStart, namesLoadedAt: nil, busy: true, now: at(1)) && !src.requestList(.sessionStart, namesLoadedAt: nil, busy: false, now: at(1)) && load(home)?["lr"] as? Int == lr1)
    check("HV10 the window opening while it waits: nothing", !src.requestList(.windowOpen, namesLoadedAt: nil, busy: false, now: at(2)))
    check("HV10 Refresh while the load is under way: nothing", !src.requestList(.refresh, namesLoadedAt: nil, busy: true, now: at(3)) && load(home)?["lr"] as? Int == lr1)
    src.ack(list: true, search: false)
    check("HV10 loaded: open within 10 minutes asks nothing", !src.requestList(.windowOpen, namesLoadedAt: at(5), busy: false, now: at(300)) && !src.requestList(.sessionStart, namesLoadedAt: at(5), busy: false, now: at(300)))
    check("HV10 open after 10 minutes asks", src.requestList(.windowOpen, namesLoadedAt: at(5), busy: false, now: at(700)) && (load(home)?["lr"] as? Int ?? 0) > (lr1 ?? 0))
    src.ack(list: true, search: false)
    check("HV10 Refresh asks whatever the age", src.requestList(.refresh, namesLoadedAt: at(690), busy: false, now: at(700)) && src.isWaiting)
    check("HV10 Try again after Refresh stopped part way (waiting, not busy) asks again", src.requestList(.tryAgain, namesLoadedAt: at(690), busy: false, now: at(710)))
    src.stop()
}

// HV11 the lease: until is now + 900, rewritten only when less than 600 s remain
do {
    let home = freshHome("hv11")
    let src = source(home) { [:] }
    src.start(now: t0)
    func until() -> Int? { load(home)?["until"] as? Int }
    check("HV11 start: until = now + 900", until() == atNow + 900)
    src.renew(now: at(60))
    check("HV11 840 s remain: not rewritten", until() == atNow + 900)
    src.renew(now: at(299))
    check("HV11 601 s remain: not rewritten", until() == atNow + 900)
    src.renew(now: at(300))
    check("HV11 600 s remain: not rewritten", until() == atNow + 900)
    src.renew(now: at(301))
    check("HV11 599 s remain: rewritten to now + 900", until() == atNow + 1201, "\(String(describing: until()))")
    src.renew(now: at(302))
    check("HV11 and then not again", until() == atNow + 1201)
    check("HV11 about one write every 5 minutes: 5 minutes later", { src.renew(now: at(602)); return until() == atNow + 1502 }(), "\(String(describing: until()))")
    src.stop()
    src.renew(now: at(2000))
    check("HV11 a renew after stop writes nothing", load(home) == nil)
}

// HV12 AppFlags.check (the same numbers JEB_BANNER_CHECK=1 reports)
do {
    let r = AppFlags.check()
    check("HV12 AppFlags.check passes (\(r.checks) checks)", r.failures.isEmpty && r.checks > 25, "\(r.failures)")
}

func checkEq<T: Equatable>(_ name: String, _ got: T, _ want: T) { check(name, got == want, "got \(got), want \(want)") }

// HV13 (the plan's HV9) only live sessions' records are opened
do {
    let home = freshHome("hv13")
    let slices: [String: Data] = ["tok-dead": sealed(listPlain(lr: atNow))]
    var liveSet: Set<String> = ["tok-live"]
    let src = SlackStoreNames(home: home, slices: { slices }, live: { liveSet }, makeKey: { appPrivate }, makeKid: { kid })
    src.start(now: t0)
    _ = src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: t0)
    check("HV13 a sealed record under a token that is not live gives nothing", src.poll(now: at(1)).isEmpty)
    liveSet.insert("tok-dead")
    check("HV13 once the session is live its record opens", src.poll(now: at(2)).first?.token == "tok-dead")
    src.stop()
}

// HV13b (the plan's HV9b) the first token to answer a request is the one heard; a second answering the same one is ignored and logged once
do {
    let home = freshHome("hv13b")
    var slices: [String: Data] = [:]
    var lines: [String] = []
    let src = SlackStoreNames(home: home, slices: { slices }, live: { ["tok-a", "tok-b"] }, log: { lines.append($0) }, makeKey: { appPrivate }, makeKid: { kid })
    src.start(now: t0)
    _ = src.requestList(.appStart, namesLoadedAt: nil, busy: false, now: t0)
    slices = ["tok-a": sealed(listPlain(lr: atNow)), "tok-b": sealed(listPlain(lr: atNow, chan: "[[\"C0EXAMPLE09\",\"other-example\"]]"))]
    let got = src.poll(now: at(1))
    checkEq("HV13b only the first token's answer is returned", got.map { $0.token }, ["tok-a"])
    checkEq("HV13b one log line", lines, ["slack: two answers for one request"])
    slices["tok-b"] = sealed(listPlain(lr: atNow, "done", chan: "[[\"C0EXAMPLE09\",\"other-example\"]]"))
    check("HV13b a later answer of the other token is still ignored", src.poll(now: at(2)).isEmpty)
    checkEq("HV13b and not logged again", lines.count, 1)
    slices["tok-a"] = sealed(listPlain(lr: atNow, "done"))
    checkEq("HV13b the pinned token goes on being heard", src.poll(now: at(3)).map { $0.token }, ["tok-a"])
    // a search: the same
    _ = src.search(kind: .users, q: "sam", now: at(4))
    let seqNow = Int(t0.timeIntervalSince1970) + 4
    slices = ["tok-a": sealed(searchPlain(sq: seqNow)), "tok-b": sealed(searchPlain(sq: seqNow, found: "[[\"U0EXAMPLE09\",\"Other Person\"]]"))]
    checkEq("HV13b a search is pinned the same way", src.poll(now: at(5)).map { $0.token }, ["tok-a"])
    checkEq("HV13b and logged once for it", lines.count, 2)
    src.stop()
}

// HV14 (the plan's HV10) a slackLoad written by something else is put back on the lease check, and said once
do {
    let home = freshHome("hv14")
    var lines: [String] = []
    let src = SlackStoreNames(home: home, slices: { [:] }, log: { lines.append($0) }, makeKey: { appPrivate }, makeKid: { kid })
    src.start(now: t0)
    func foreign(_ lr: Int) {
        var doc = flagsDoc(home) ?? [:]
        doc["slackLoad"] = ["k": "", "kid": "ffeeddccbbaa99887766554433221100", "lr": lr, "pub": "AAAA", "q": "", "seq": 0, "until": atNow + 800, "v": 1, "w": 0] as [String: Any]
        try! JSONSerialization.data(withJSONObject: doc).write(to: URL(fileURLWithPath: flagsPath(home)))
    }
    src.renew(now: at(60))
    checkEq("HV14 untouched: nothing is said", lines, [])
    foreign(7)
    src.renew(now: at(120))
    check("HV14 our kid and key are back in flags.json", load(home)?["kid"] as? String == kid && load(home)?["pub"] as? String == pubB64 && load(home)?["lr"] as? Int == 0, "\(String(describing: load(home)))")
    checkEq("HV14 it is said once", lines, ["slack: load signal changed outside Jeb"])
    foreign(8)
    src.renew(now: at(180))
    check("HV14 put back again, not said again", load(home)?["kid"] as? String == kid && lines.count == 1, "\(lines)")
    src.stop()
}

exit(failed == 0 ? 0 : 1)
