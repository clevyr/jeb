// The Slack name records, app side (docs/design/connectors.md, 3.18): opening of the sealed records the plugin leaves in the store. The app
// itself never calls Slack (the plugin makes the read-only lookups); what is kept here is the strict reader of the sealed envelope (the scheme
// mod/hooks/slack-dir.ts seals) and of its v2 plaintext (the list load's progress and channels, the latest search's progress and results),
// with the checks that hold whatever the plugin did. `slackDirectory(fromPlaintext:)` reads the older v1 directory plaintext and is kept for
// the shared vector.
//
// Foundation and CryptoKit only, plus SlackScope, SlackWhitelist and Sanitize. Nothing here touches a window, a file or the clock, so the whole of it is testable.

import CryptoKit
import Foundation

enum SlackDirLimits {
    static let hkdfInfo = "jeb slackdir v1"
    static let responseBytes = 256 << 10   // the largest sealed copy opened
    static let maxEntries = 1000
    static let nameMax = 80
}

struct SlackDirEntry: Equatable {
    var id: String
    var name: String
}

struct SlackDirectory: Equatable {
    var channels: [SlackDirEntry] = []
    var people: [SlackDirEntry] = []
    /// The plugin's list was cut short (by its cap or by the connector).
    var more = false

    func entries(_ kind: SlackScope.Kind) -> [SlackDirEntry] { kind == .channel ? channels : people }
}

/// The plaintext the plugin sealed: `{"v":1,"channels":[[id,name],...],"people":[[id,name],...],"more":bool}`, re-checked here
/// whatever the plugin did: names cleaned, an ID of the wrong shape or a repeat dropped, at most `maxEntries` in all.
func slackDirectory(fromPlaintext data: Data) -> SlackDirectory? {
    guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          Set(obj.keys) == ["v", "channels", "people", "more"],
          let v = obj["v"] as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID(), v.doubleValue == 1,
          let more = obj["more"] as? NSNumber, CFGetTypeID(more) == CFBooleanGetTypeID(),
          let rawChannels = obj["channels"] as? [Any], let rawPeople = obj["people"] as? [Any] else { return nil }
    var dir = SlackDirectory(more: more.boolValue)
    var seen = Set<String>()
    func take(_ raw: [Any], _ kind: SlackScope.Kind) -> [SlackDirEntry]? {
        var out: [SlackDirEntry] = []
        for item in raw {
            guard let pair = item as? [Any], pair.count == 2, let rawID = pair[0] as? String, let rawName = pair[1] as? String else { return nil }
            guard let id = SlackScope.parseID(rawID, kind: kind), id == rawID, !seen.contains(id) else { continue }
            if seen.count >= SlackDirLimits.maxEntries { dir.more = true; break }
            seen.insert(id)
            out.append(SlackDirEntry(id: id, name: cleanSlackName(rawName) ?? id))
        }
        return out
    }
    guard let channels = take(rawChannels, .channel), let people = take(rawPeople, .person) else { return nil }
    dir.channels = channels
    dir.people = people
    return dir
}

/// Opens a sealed answer with the request's private key: ECDH with the plugin's one-off public key (`epk`, 65 bytes, x963), HKDF-SHA256
/// (salt: the request id as UTF-8, info "jeb slackdir v1") to a 32-byte key, AES-256-GCM over `ct` (ciphertext then the 16-byte tag)
/// with the 12-byte `iv`. nil for anything that does not open: a wrong key, a changed byte, a wrong length.
func openSlackDirPlaintext(epk: String, iv: String, ct: String, reqId: String, key: P256.KeyAgreement.PrivateKey) -> Data? {
    guard let epkBytes = Data(base64Encoded: epk), epkBytes.count == 65, epkBytes.first == 0x04,
          let ivBytes = Data(base64Encoded: iv), ivBytes.count == 12,
          let ctBytes = Data(base64Encoded: ct), ctBytes.count >= 16, ctBytes.count <= SlackDirLimits.responseBytes,
          let peer = try? P256.KeyAgreement.PublicKey(x963Representation: epkBytes),
          let secret = try? key.sharedSecretFromKeyAgreement(with: peer),
          let nonce = try? AES.GCM.Nonce(data: ivBytes) else { return nil }
    let aes = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(reqId.utf8), sharedInfo: Data(SlackDirLimits.hkdfInfo.utf8), outputByteCount: 32)
    guard let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ctBytes.dropLast(16), tag: ctBytes.suffix(16)) else { return nil }
    return try? AES.GCM.open(box, using: aes)
}

/// What a v2 plaintext says, checked and cleaned. `lp`/`sp` are nil when the record carries no list load / no search.
struct SlackLoadPayload: Equatable {
    var lr = 0
    var lp: SlackListUpdate.Phase?
    var pg = 0
    var more = false
    var chan: [SlackEntry] = []
    var sq = 0
    var sk: SlackSearchKind?
    var sp: SlackSearchUpdate.Phase?
    var found: [SlackEntry] = []
    var err: SlackLoadError?

    /// The list load this record answers, when it is the load `lr`.
    func listUpdate(waitingFor lr: Int) -> SlackListUpdate? {
        guard lr > 0, self.lr == lr, let lp else { return nil }
        return SlackListUpdate(lr: lr, phase: lp, page: pg, more: more, channels: chan, err: lp == .error ? (err ?? .unreadable) : nil)
    }

    /// The search this record answers, when it is the search `seq` of kind `kind`.
    func searchUpdate(seq: Int, kind: SlackSearchKind) -> SlackSearchUpdate? {
        guard seq > 0, sq == seq, sk == kind, let sp else { return nil }
        return SlackSearchUpdate(seq: seq, kind: kind, phase: sp, found: found, err: sp == .error ? (err ?? .unreadable) : nil)
    }
}

/// The v2 plaintext the plugin sealed: `{"v":2,"lr":N,"lp":"reading"|"done"|"error","pg":n,"more":b,"chan":[[id,name]…],"sq":N,
/// "sk":"users"|"channels","sp":"searching"|"done"|"error","found":[[id,name]…],"err":"auth"|"hung"|"busy"|"unreadable"|""}` or the empty
/// ack `{"v":2,"lr":0,"sq":0}`. `v`, `lr` and `sq` are required; any other key is optional but, when present, strict; an unknown key
/// refuses the record. IDs are re-checked whatever the plugin did: `chan` and a channels search hold channel IDs, a users search person
/// IDs; a DM ID, an ID of the wrong kind or a repeat is dropped; names are cleaned and a token-shaped name is dropped with its entry.
func slackLoadPayload(fromPlaintext data: Data) -> SlackLoadPayload? {
    guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          Set(obj.keys).isSubset(of: ["v", "lr", "lp", "pg", "more", "chan", "sq", "sk", "sp", "found", "err"]),
          obj["v"] != nil, obj["lr"] != nil, obj["sq"] != nil else { return nil }
    func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
    func int(_ key: String, max: Int = Int(Int32.max) * 1000) -> Int? {
        guard let n = obj[key] as? NSNumber, !isBool(n), n.doubleValue == n.doubleValue.rounded(), n.doubleValue >= 0, n.doubleValue <= Double(max) else { return nil }
        return n.intValue
    }
    guard let v = int("v"), v == 2, let lr = int("lr"), let sq = int("sq") else { return nil }
    var p = SlackLoadPayload(lr: lr, sq: sq)
    if obj["lp"] != nil {
        guard let t = obj["lp"] as? String else { return nil }
        switch t {
        case "reading": p.lp = .reading
        case "done": p.lp = .done
        case "error": p.lp = .error
        default: return nil
        }
    }
    if obj["pg"] != nil { guard let n = int("pg", max: 1000) else { return nil }; p.pg = n }
    if obj["more"] != nil { guard let n = obj["more"] as? NSNumber, isBool(n) else { return nil }; p.more = n.boolValue }
    if obj["sk"] != nil { guard let t = obj["sk"] as? String, let k = SlackSearchKind(rawValue: t) else { return nil }; p.sk = k }
    if obj["sp"] != nil {
        guard let t = obj["sp"] as? String else { return nil }
        switch t {
        case "searching": p.sp = .searching
        case "done": p.sp = .done
        case "error": p.sp = .error
        default: return nil
        }
    }
    if obj["err"] != nil {
        guard let t = obj["err"] as? String else { return nil }
        if !t.isEmpty { guard let e = SlackLoadError(rawValue: t) else { return nil }; p.err = e }
    }
    func take(_ key: String, _ kind: SlackScope.Kind) -> [SlackEntry]? {
        guard let raw = obj[key] else { return [] }
        guard let items = raw as? [Any] else { return nil }
        var out: [SlackEntry] = [], seen = Set<String>()
        for item in items {
            guard let pair = item as? [Any], pair.count == 2, let rawID = pair[0] as? String, let rawName = pair[1] as? String else { return nil }
            guard let id = SlackScope.parseID(rawID, kind: kind), id == rawID, id.first != "D", !seen.contains(id) else { continue }
            guard !Sanitize.hasTokenShape(Array(rawName.utf8)) else { continue }
            if seen.count >= SlackDirLimits.maxEntries { break }
            seen.insert(id)
            out.append(SlackEntry(id: id, name: cleanSlackName(rawName) ?? id))
        }
        return out
    }
    guard let chan = take("chan", .channel) else { return nil }
    p.chan = chan
    guard let found = take("found", p.sk == .channels ? .channel : .person) else { return nil }
    p.found = found
    return p
}
