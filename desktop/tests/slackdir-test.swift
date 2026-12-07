// Slack directory test, app side (docs/design/connectors.md, 3.18). Plain swiftc; prints "ok" / "FAIL" rows.
// Arguments: a work folder (unused) and mod/tests/fixtures/slackdir-vector.ts (the vector the plugin's own test also checks). Run with TZ=UTC.
import CryptoKit
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
var failed = 0
func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
    if cond { print("ok    \(name)") } else { failed += 1; print("FAIL  \(name) \(detail())") }
}
func text(_ d: Data) -> String { String(decoding: d, as: UTF8.self) }

let vectorPath = CommandLine.arguments[2]
let fm = FileManager.default

// The vector: the one-line String.raw literal in the .ts file.
func vector() -> [String: Any]? {
    guard let src = fm.contents(atPath: vectorPath).flatMap({ String(data: $0, encoding: .utf8) }),
          let line = src.components(separatedBy: "\n").first(where: { $0.hasPrefix("export const SLACKDIR_VECTOR = String.raw`") && $0.hasSuffix("`") }),
          let open = line.firstIndex(of: "`") else { return nil }
    let json = String(line[line.index(after: open)..<line.index(before: line.endIndex)])
    return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
}

func plain(channels: String = "[[\"C0AAAAAA1\",\"Channel-One\"],[\"C0AAAAAA2\",\"private-one\"],[\"D0AAAAAA3\",\"DM: person-one\"]]",
           people: String = "[[\"U0AAAAAA4\",\"Person-Two\"]]", more: Bool = false) -> String {
    "{\"v\":1,\"channels\":\(channels),\"people\":\(people),\"more\":\(more)}"
}

// A2 the shared vector
if let v = vector(), let app = v["app"] as? [String: String], let mod = v["mod"] as? [String: String], let exp = v["expected"] as? [String: String],
   let reqId = v["reqId"] as? String, let plaintext = v["plaintext"] as? String, let infoText = v["hkdfInfo"] as? String,
   let appPrivate = (app["privateRaw"]).flatMap({ Data(base64Encoded: $0) }).flatMap({ try? P256.KeyAgreement.PrivateKey(rawRepresentation: $0) }),
   let modPrivate = (mod["privateRaw"]).flatMap({ Data(base64Encoded: $0) }).flatMap({ try? P256.KeyAgreement.PrivateKey(rawRepresentation: $0) }),
   let modPublic = (mod["publicX963"]).flatMap({ Data(base64Encoded: $0) }).flatMap({ try? P256.KeyAgreement.PublicKey(x963Representation: $0) }) {
    check("A2 info matches", infoText == SlackDirLimits.hkdfInfo)
    check("A2 app public key", appPrivate.publicKey.x963Representation.base64EncodedString() == app["publicX963"])
    let secret = try! appPrivate.sharedSecretFromKeyAgreement(with: modPublic)
    check("A2 shared secret", secret.withUnsafeBytes { Data($0) }.base64EncodedString() == (v["sharedSecret"] as? String))
    let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(reqId.utf8), sharedInfo: Data(infoText.utf8), outputByteCount: 32)
    check("A2 derived key", key.withUnsafeBytes { Data($0) }.base64EncodedString() == (v["key"] as? String))
    let opened = openSlackDirPlaintext(epk: exp["epk"]!, iv: exp["iv"]!, ct: exp["ct"]!, reqId: reqId, key: appPrivate)
    check("A2 decrypts to the plaintext", opened.map(text) == plaintext)
    // sealing with the mod's key and the vector's IV reproduces the vector's bytes
    let nonce = try! AES.GCM.Nonce(data: Data(base64Encoded: exp["iv"]!)!)
    let box = try! AES.GCM.seal(Data(plaintext.utf8), using: key, nonce: nonce)
    check("A2 sealing reproduces ct", (box.ciphertext + box.tag).base64EncodedString() == exp["ct"] && modPrivate.publicKey.x963Representation.base64EncodedString() == exp["epk"])
    let wrongKey = P256.KeyAgreement.PrivateKey()
    check("A2 wrong key opens nothing", openSlackDirPlaintext(epk: exp["epk"]!, iv: exp["iv"]!, ct: exp["ct"]!, reqId: reqId, key: wrongKey) == nil)
    check("A2 wrong request id opens nothing", openSlackDirPlaintext(epk: exp["epk"]!, iv: exp["iv"]!, ct: exp["ct"]!, reqId: "ffeeddccbbaa99887766554433221100", key: appPrivate) == nil)
    var ct = Data(base64Encoded: exp["ct"]!)!
    ct[ct.count - 1] ^= 1
    check("A2 flipped tag opens nothing", openSlackDirPlaintext(epk: exp["epk"]!, iv: exp["iv"]!, ct: ct.base64EncodedString(), reqId: reqId, key: appPrivate) == nil)
    ct[ct.count - 1] ^= 1; ct[0] ^= 1
    check("A2 flipped ciphertext opens nothing", openSlackDirPlaintext(epk: exp["epk"]!, iv: exp["iv"]!, ct: ct.base64EncodedString(), reqId: reqId, key: appPrivate) == nil)
    check("A2 short iv or ct opens nothing", openSlackDirPlaintext(epk: exp["epk"]!, iv: "AAAA", ct: exp["ct"]!, reqId: reqId, key: appPrivate) == nil
        && openSlackDirPlaintext(epk: exp["epk"]!, iv: exp["iv"]!, ct: "AAAA", reqId: reqId, key: appPrivate) == nil
        && openSlackDirPlaintext(epk: "AAAA", iv: exp["iv"]!, ct: exp["ct"]!, reqId: reqId, key: appPrivate) == nil)
    let dir = opened.flatMap { slackDirectory(fromPlaintext: $0) }
    check("A2 vector directory", dir == SlackDirectory(channels: [SlackDirEntry(id: "C0AAAAAA1", name: "channel-one"), SlackDirEntry(id: "C0AAAAAA2", name: "private-one"), SlackDirEntry(id: "D0AAAAAA3", name: "DM: person-one")], people: [SlackDirEntry(id: "U0AAAAAA4", name: "person-two")], more: false), "\(String(describing: dir))")
} else {
    check("A2 vector could be read", false, vectorPath)
}

// A4 sanitising
do {
    check("A4 control and bidi stripped", cleanSlackName("a\u{202E}b\u{0007}c\u{200B}d\n\u{2028}e") == "abcde", "\(String(describing: cleanSlackName("a\u{202E}b\u{0007}c\u{200B}d\n\u{2028}e")))")
    check("A4 trimmed, empty is nil", cleanSlackName("  x  ") == "x" && cleanSlackName(" \u{202E} ") == nil)
    check("A4 cap of 80", cleanSlackName(String(repeating: "é", count: 200))?.count == 80)
    let messy = plain(channels: "[[\"C0AAAAAA1\",\"a\\u202Eb\"],[\"c0aaaaaa2\",\"lower\"],[\"C0AAAAAA1\",\"dupe\"],[\"U0AAAAAA4\",\"wrong kind\"],[\"C0AAAAAA5\",\"\\u202E\"]]",
                      people: "[[\"U0AAAAAA4\",\"p\"],[\"C0AAAAAA1\",\"wrong kind\"]]")
    let dir = slackDirectory(fromPlaintext: Data(messy.utf8))
    check("A4 bad IDs dropped, dupes collapsed, empty name falls back to the ID", dir == SlackDirectory(channels: [SlackDirEntry(id: "C0AAAAAA1", name: "ab"), SlackDirEntry(id: "C0AAAAAA5", name: "C0AAAAAA5")], people: [SlackDirEntry(id: "U0AAAAAA4", name: "p")], more: false), "\(String(describing: dir))")
    let many = (0..<1100).map { "[\"" + String(format: "C%014d", $0) + "\",\"n\($0)\"]" }.joined(separator: ",")
    let capped = slackDirectory(fromPlaintext: Data(plain(channels: "[\(many)]").utf8))
    check("A4 cap of 1000 sets more", capped?.channels.count == 1000 && capped?.more == true)
    check("A4 wrong shape", slackDirectory(fromPlaintext: Data("{\"v\":1,\"channels\":[],\"people\":[]}".utf8)) == nil
        && slackDirectory(fromPlaintext: Data("{\"v\":1,\"channels\":[[\"C0AAAAAA1\"]],\"people\":[],\"more\":false}".utf8)) == nil
        && slackDirectory(fromPlaintext: Data("{\"v\":2,\"channels\":[],\"people\":[],\"more\":false}".utf8)) == nil
        && slackDirectory(fromPlaintext: Data("{\"v\":1,\"channels\":[],\"people\":[],\"more\":1}".utf8)) == nil)
}

// A5 the v2 plaintext (the list load's and the latest search's progress)
do {
    func parse(_ json: String) -> SlackLoadPayload? { slackLoadPayload(fromPlaintext: Data(json.utf8)) }
    let ack = parse("{\"v\":2,\"lr\":0,\"sq\":0}")
    check("A5 the empty ack parses, answers nothing", ack == SlackLoadPayload() && ack?.listUpdate(waitingFor: 1) == nil && ack?.searchUpdate(seq: 1, kind: .users) == nil, "\(String(describing: ack))")
    let list = "{\"v\":2,\"lr\":7,\"lp\":\"reading\",\"pg\":2,\"more\":false,\"chan\":[[\"C0AAAAAA1\",\"Channel-One\"],[\"G0AAAAAA2\",\"private-one\"]],\"sq\":0}"
    let lp = parse(list)
    check("A5 a list record", lp?.lr == 7 && lp?.lp == .reading && lp?.pg == 2 && lp?.more == false && lp?.chan == [SlackEntry(id: "C0AAAAAA1", name: "Channel-One"), SlackEntry(id: "G0AAAAAA2", name: "private-one")], "\(String(describing: lp))")
    check("A5 it answers only the load it is for", lp?.listUpdate(waitingFor: 7)?.channels.count == 2 && lp?.listUpdate(waitingFor: 8) == nil && lp?.listUpdate(waitingFor: 0) == nil)
    check("A5 no search part, no search update", lp?.searchUpdate(seq: 1, kind: .users) == nil)
    let search = parse("{\"v\":2,\"lr\":0,\"sq\":9,\"sk\":\"users\",\"sp\":\"done\",\"found\":[[\"U0AAAAAA4\",\"Person-Two\"],[\"W0AAAAAA5\",\"Person-Five\"]]}")
    check("A5 a search record answers its seq and kind only", search?.searchUpdate(seq: 9, kind: .users)?.found.map { $0.id } == ["U0AAAAAA4", "W0AAAAAA5"] && search?.searchUpdate(seq: 8, kind: .users) == nil && search?.searchUpdate(seq: 9, kind: .channels) == nil)
    let done = parse("{\"v\":2,\"lr\":7,\"lp\":\"done\",\"pg\":5,\"more\":true,\"chan\":[],\"sq\":0}")
    check("A5 done with more", done?.listUpdate(waitingFor: 7)?.phase == .done && done?.listUpdate(waitingFor: 7)?.more == true)
    let err = parse("{\"v\":2,\"lr\":7,\"lp\":\"error\",\"err\":\"auth\",\"sq\":0}")
    check("A5 an error carries its kind", err?.listUpdate(waitingFor: 7)?.err == .auth && err?.listUpdate(waitingFor: 7)?.phase == .error)
    check("A5 an error with an empty kind reads as unreadable", parse("{\"v\":2,\"lr\":7,\"lp\":\"error\",\"err\":\"\",\"sq\":0}")?.listUpdate(waitingFor: 7)?.err == .unreadable)
    check("A5 a DM ID and an ID of the wrong kind are dropped", parse("{\"v\":2,\"lr\":1,\"lp\":\"done\",\"chan\":[[\"D0AAAAAA3\",\"dm\"],[\"U0AAAAAA4\",\"person\"],[\"C0AAAAAA1\",\"ok\"]],\"sq\":0}")?.chan == [SlackEntry(id: "C0AAAAAA1", name: "ok")])
    check("A5 a channels search holds channel IDs, a users search person IDs", parse("{\"v\":2,\"lr\":0,\"sq\":1,\"sk\":\"channels\",\"sp\":\"done\",\"found\":[[\"C0AAAAAA1\",\"c\"],[\"U0AAAAAA4\",\"p\"]]}")?.found.map { $0.id } == ["C0AAAAAA1"]
        && parse("{\"v\":2,\"lr\":0,\"sq\":1,\"sk\":\"users\",\"sp\":\"done\",\"found\":[[\"C0AAAAAA1\",\"c\"],[\"U0AAAAAA4\",\"p\"]]}")?.found.map { $0.id } == ["U0AAAAAA4"])
    check("A5 a token-shaped name drops its entry", parse("{\"v\":2,\"lr\":1,\"lp\":\"done\",\"chan\":[[\"C0AAAAAA1\",\"xoxb-123-abc\"],[\"C0AAAAAA2\",\"fine\"]],\"sq\":0}")?.chan == [SlackEntry(id: "C0AAAAAA2", name: "fine")])
    check("A5 names are cleaned, repeats collapse, lowercase IDs drop", parse("{\"v\":2,\"lr\":1,\"lp\":\"done\",\"chan\":[[\"C0AAAAAA1\",\"a\\u202Eb\"],[\"C0AAAAAA1\",\"dupe\"],[\"c0aaaaaa2\",\"lower\"]],\"sq\":0}")?.chan == [SlackEntry(id: "C0AAAAAA1", name: "ab")])
    let many = (0..<1100).map { "[\"" + String(format: "C%014d", $0) + "\",\"n\($0)\"]" }.joined(separator: ",")
    check("A5 at most 1000 entries", parse("{\"v\":2,\"lr\":1,\"lp\":\"done\",\"chan\":[\(many)],\"sq\":0}")?.chan.count == 1000)
    let bad = [
        "{\"v\":1,\"lr\":0,\"sq\":0}", "{\"v\":3,\"lr\":0,\"sq\":0}", "{\"v\":true,\"lr\":0,\"sq\":0}", "{\"lr\":0,\"sq\":0}", "{\"v\":2,\"sq\":0}", "{\"v\":2,\"lr\":0}",
        "{\"v\":2,\"lr\":0,\"sq\":0,\"extra\":1}", "{\"v\":2,\"lr\":-1,\"sq\":0}", "{\"v\":2,\"lr\":1.5,\"sq\":0}", "{\"v\":2,\"lr\":\"1\",\"sq\":0}", "{\"v\":2,\"lr\":true,\"sq\":0}",
        "{\"v\":2,\"lr\":1,\"lp\":\"busy\",\"sq\":0}", "{\"v\":2,\"lr\":1,\"lp\":3,\"sq\":0}", "{\"v\":2,\"lr\":0,\"sq\":1,\"sk\":\"people\"}", "{\"v\":2,\"lr\":0,\"sq\":1,\"sp\":\"x\"}",
        "{\"v\":2,\"lr\":1,\"lp\":\"error\",\"err\":\"boom\",\"sq\":0}", "{\"v\":2,\"lr\":1,\"more\":1,\"sq\":0}", "{\"v\":2,\"lr\":1,\"pg\":-1,\"sq\":0}", "{\"v\":2,\"lr\":1,\"chan\":{},\"sq\":0}",
        "{\"v\":2,\"lr\":1,\"chan\":[[\"C0AAAAAA1\"]],\"sq\":0}", "{\"v\":2,\"lr\":1,\"chan\":[[\"C0AAAAAA1\",5]],\"sq\":0}", "[]", "not json", "",
    ]
    check("A5 wrong shapes are refused (\(bad.count) cases)", bad.allSatisfy { parse($0) == nil }, "\(bad.filter { parse($0) != nil })")
    check("A5 a v1 directory is not a v2 record", parse(plain()) == nil)
}

exit(failed == 0 ? 0 : 1)
