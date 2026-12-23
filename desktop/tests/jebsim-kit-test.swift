// Chunk 3.10a tests for the kit (Kit, KitDerive, KitHints, the style bible's vocabulary), compiled with jebsim-test.swift by
// run-jebsim-test.sh. main.swift calls runKitTests. K1 and K2 read the contract fixture (mod/tests/fixtures/story-contract.ts); K4 and K7
// compare kit-golden.txt, rewritten when JEBSIM_UPDATE_KIT=1 (run-jebsim-test.sh --update). No I/O besides those two files.
import Foundation
import JebSim

/// The one-line single-quoted literal after `export const <name> =` in the contract fixture (the value sits on the next line).
private func contractLiteral(_ name: String) -> String? {
    guard let repo = ProcessInfo.processInfo.environment["JEBSIM_REPO"],
          let ts = try? String(contentsOfFile: repo + "/mod/tests/fixtures/story-contract.ts", encoding: .utf8) else { return nil }
    let lines = ts.components(separatedBy: "\n")
    guard let i = lines.firstIndex(where: { $0.hasPrefix("export const \(name) =") }), i + 1 < lines.count else { return nil }
    let v = lines[i + 1].trimmingCharacters(in: .whitespaces)
    guard v.hasPrefix("'"), v.hasSuffix("'") else { return nil }
    return String(v.dropFirst().dropLast())
}

/// STORY_KIT_VECTORS: each line `  ['name', 'input', 'outcome'],` between the declaration and the closing bracket.
private func contractVectors() -> [(name: String, input: String, out: String)]? {
    guard let repo = ProcessInfo.processInfo.environment["JEBSIM_REPO"],
          let ts = try? String(contentsOfFile: repo + "/mod/tests/fixtures/story-contract.ts", encoding: .utf8),
          let start = ts.range(of: "export const STORY_KIT_VECTORS") else { return nil }
    var rows: [(String, String, String)] = []
    for line in ts[start.upperBound...].components(separatedBy: "\n") where line.hasPrefix("  ['") && line.hasSuffix("'],") {
        let parts = String(line.dropFirst(4).dropLast(3)).components(separatedBy: "', '")
        guard parts.count == 3 else { return nil }
        rows.append((parts[0], parts[1], parts[2]))
    }
    return rows
}

/// A seeded stream for the random derivations.
private struct Stream {
    var state: UInt64
    mutating func below(_ n: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(max(1, n)))
    }
}

/// The fixed inputs of the derive golden: id, kind, role, trait.
private let deriveInputs: [(String, String, EntityRole, String)] = [
    ("e0000000000a1", "mule", .figure, "stubborn as a fencepost"),
    ("e0000000000a2", "cart", .thing, "squeaks on every turn"),
    ("e0000000000a3", "wagon", .thing, "a red wagon with green trim"),
    ("e0000000000a4", "chapel", .place, "white and quiet"),
    ("e0000000000a5", "fire", .thing, "burns low and steady"),
    ("e0000000000a6", "spring", .place, "cool, clear and easy to miss"),
    ("e0000000000a7", "creek", .place, "runs loud after rain"),
    ("e0000000000a8", "well", .place, "deep and old"),
    ("e0000000000a9", "mill", .place, "grinds corn on Saturdays"),
    ("e0000000000b1", "barn", .place, "leans a little"),
    ("e0000000000b2", "store", .place, "sells nails and gossip"),
    ("e0000000000b3", "fiddler", .figure, "plays for whoever listens"),
    ("e0000000000b4", "tinker", .figure, "fixes what the farm breaks"),
    ("e0000000000b5", "peddler", .figure, "sells whatever the road provides"),
    ("e0000000000b6", "hired hand", .figure, "works from sunup to dark"),
    ("e0000000000b7", "lamplighter", .figure, "keeps the lantern burning"),
    ("e0000000000b8", "lantern", .thing, "burns low and steady"),
    ("e0000000000b9", "weathervane", .thing, "points wherever the wind says"),
    ("e0000000000c1", "crossroads", .place, "where the folks all pass through"),
    ("e0000000000c2", "postmaster", .figure, "knows everybody's business"),
    ("e0000000000c3", "storyteller", .figure, "spins a yarn out of nothin'"),
    ("e0000000000c4", "hen", .figure, "gray and gold feathers"),
    ("e0000000000c5", "drover", .figure, "walks the long road home"),
    ("e0000000000c6", "stranger", .figure, "a blue coat and a yellow hat"),
    ("e0000000000c7", "stranger", .figure, ""),
    ("e0000000000c8", "mule", .place, "no hint for a place"),
    ("e0000000000c9", "odd thing", .thing, "nobody can say"),
    ("e0000000000d1", "odd place", .place, "off the map"),
    ("e0000000000d2", "ox cart", .thing, "slow and sure"),
    ("e0000000000d3", "pond", .place, "still and green"),
]

func runKitTests(_ check: (String, Bool) -> Void) {
    let env = ProcessInfo.processInfo.environment

    // K1: the Swift vocabulary equals the contract's, byte for byte
    if let v = contractLiteral("STORY_KIT_VOCAB") {
        check("K1 the Swift vocabulary (StyleBible.kitVocabJSON) equals STORY_KIT_VOCAB, byte for byte", StyleBible.kitVocabJSON == v)
    } else {
        check("K1 the contract's STORY_KIT_VOCAB is readable (JEBSIM_REPO)", false)
    }
    check("K1 the bible is version 2 with a setpiece crowd of 3 and no per-beat counts", StyleBible.version == 2 && StyleBible.setpieceCrowd == 3)
    check("K1 the sprite limits for 3.17: side 6 to 16, 1 or 2 frames, 1024 bytes, 0.2 opaque", StyleBible.spriteSides == 6...16 && StyleBible.spriteFrames == 1...2 && StyleBible.spriteBytes == 1024 && StyleBible.spriteOpaque == 0.2)
    check("K1 the vocabulary holds about a hundred values", (80...120).contains(StyleBible.kitValueCount))
    let words = Set(StoryText.banned)
    let vocabWords = StyleBible.kitForms + StyleBible.kitSizes + StyleBible.kitColours + StyleBible.kitAirBands + StyleBible.kitFeatures + StyleBible.kitSlots.values.flatMap { $0.values.flatMap { $0 } }
    check("K1 no vocabulary value is a banned word, and every value is a lowercase word", vocabWords.allSatisfy { !words.contains($0) && !$0.isEmpty && $0.utf8.allSatisfy { $0 >= 0x61 && $0 <= 0x7A } })

    // K2: the contract's vectors: valid kits admitted as canonical bytes, invalid ones replaced
    if let vectors = contractVectors(), !vectors.isEmpty {
        for v in vectors {
            let a = StoryGate.admitKit(json: v.input)
            if v.out == "derived" {
                check("K2 \(v.name): replaced by a derived kit", a.kit == nil && a.why == .kitReplaced)
            } else {
                check("K2 \(v.name): admitted as the canonical bytes", a.kit?.json == v.out)
            }
        }
        check("K2 the contract holds both admitted and replaced vectors", vectors.contains { $0.out == "derived" } && vectors.contains { $0.out != "derived" } && vectors.count >= 20)
    } else {
        check("K2 the contract's STORY_KIT_VECTORS are readable (JEBSIM_REPO)", false)
    }

    // K3: a kit's grammar-2 look stays within the look column's 512 bytes, the largest kits included
    do {
        let beast = Kit(form: "beast", size: "l", main: "copper", trim: "purple", parts: ["shape": "quadruped", "ears": "floppy", "horns": "curved", "tail": "bushy"])
        let cart = Kit(form: "object", size: "l", main: "copper", trim: "purple", parts: ["base": "square", "top": "thatched", "material": "metal"],
                       features: ["chimney", "steeple", "window", "wheel"], rests: .on("e0123456789ab"), pulledBy: beast)
        let person = Kit(form: "person", size: "l", main: "copper", trim: "purple", parts: ["build": "stocky", "skin": "brown", "hair": "curly", "hat": "bonnet", "lower": "overalls", "held": "lantern", "beard": "mustache"], rests: .on("e0123456789ab"))
        check("K3 the largest cart, person and their grammar-2 looks are admitted and within 512 bytes", [cart, person].allSatisfy { $0.isAdmitted && KitLook.encode($0).utf8.count <= 512 })
        var biggest = 0, allAdmitted = true
        for (id, kind, role, trait) in deriveInputs {
            let k = KitDerive.derive(id: id, kind: kind, role: role, trait: trait)
            biggest = max(biggest, KitLook.encode(k).utf8.count)
            allAdmitted = allAdmitted && k.isAdmitted
        }
        check("K3 every derived kit in the golden inputs is admitted and within 512 bytes", allAdmitted && biggest <= 512)
        check("K3 the grammar-2 look wraps the canonical kit with sorted keys", KitLook.encode(beast) == "{\"b\":2,\"g\":2,\"kit\":\(beast.json),\"src\":\"kit\"}")
    }

    // K4 and K7: the derive golden and the grammar 1 upgrade lines
    var golden = ""
    for (id, kind, role, trait) in deriveInputs {
        golden += "derive \(id) | \(kind) | \(role.rawValue) | \(trait) -> \(KitDerive.derive(id: id, kind: kind, role: role, trait: trait).json)\n"
    }
    for id in KitUpgrade.stockIDs { golden += "upgrade \(id) -> \(KitUpgrade.fromGrammar1(id).json)\n" }
    golden += "upgrade no-such-look -> \(KitUpgrade.fromGrammar1("no-such-look").json)\n"
    for i in 0..<3 { golden += "crowd b0000000000c1 #\(i) -> \(KitDerive.crowd(beat: "b0000000000c1", index: i).json)\n" }
    if env["JEBSIM_UPDATE_KIT"] == "1", let repo = env["JEBSIM_REPO"] {
        try? golden.write(toFile: repo + "/desktop/tests/kit-golden.txt", atomically: true, encoding: .utf8)
        print("NOTE  K4 kit-golden.txt written")
    }
    let want = env["JEBSIM_REPO"].flatMap { try? String(contentsOfFile: $0 + "/desktop/tests/kit-golden.txt", encoding: .utf8) }
    check("K4 the derive golden (30 inputs), the grammar 1 upgrades and three crowd kits equal kit-golden.txt", want == golden)
    if let want, want != golden {
        let a = golden.split(separator: "\n", omittingEmptySubsequences: false), b = want.split(separator: "\n", omittingEmptySubsequences: false)
        for i in 0..<min(a.count, b.count) where a[i] != b[i] { print("  first difference at line \(i + 1)\n  got:  \(a[i])\n  want: \(b[i])"); break }
    }
    check("K4 derive is deterministic and an id changes the kit", KitDerive.derive(id: "e1", kind: "stranger", role: .figure, trait: "x") == KitDerive.derive(id: "e1", kind: "stranger", role: .figure, trait: "x")
          && Set((0..<12).map { KitDerive.derive(id: "e\($0)", kind: "stranger", role: .figure, trait: "x").json }).count > 6)
    check("K7 every stock look id upgrades to an admitted kit, and the old fallback is the plain farm hand", KitUpgrade.stockIDs.count == 15 && KitUpgrade.stockIDs.allSatisfy { KitUpgrade.fromGrammar1($0).isAdmitted }
          && KitUpgrade.fromGrammar1("no-such-look") == KitUpgrade.fromGrammar1("hand-work") && KitUpgrade.fromGrammar1("cow").form == "beast" && KitUpgrade.fromGrammar1("opal").form == "person")
    // K7: a stored look is read in either grammar and never rewritten (reading returns a kit only)
    do {
        let k = KitDerive.derive(id: "e0000000000a1", kind: "mule", role: .figure, trait: "stubborn")
        let two = KitLook.encode(k)
        check("K7 a grammar 2 look reads back its kit", KitLook.read(two, id: "e0000000000a1", kind: "mule", role: .figure, trait: "stubborn") == k)
        check("K7 a grammar 1 look reads as its upgrade", KitLook.read("revenuer", id: "e1", kind: "peddler", role: .figure, trait: "x") == KitUpgrade.fromGrammar1("revenuer"))
        let bad = "{\"b\":2,\"g\":2,\"kit\":{\"form\":\"dragon\"},\"src\":\"kit\"}"
        check("K7 a look the bible does not admit (grammar 2 with a bad kit, or an unknown id) reads as the derived kit",
              KitLook.read(bad, id: "e1", kind: "mule", role: .figure, trait: "x") == KitDerive.derive(id: "e1", kind: "mule", role: .figure, trait: "x")
              && KitLook.read("no-such-look", id: "e1", kind: "mule", role: .figure, trait: "x") == KitDerive.derive(id: "e1", kind: "mule", role: .figure, trait: "x"))
    }

    // K5: a thousand seeded random kinds and traits all derive admitted kits (rule 4a)
    do {
        var s = Stream(state: 0x4B49_5435)
        let pieces = ["mule", "cart", "wagon", "chapel", "fire", "spring", "red", "green", "gray", "gold", "tinker", "x", "old", "zz", "hen", "mill", "ox", "pond", "blue", "black", "lane", "a", "the", "well", "creek"]
        let roles: [EntityRole] = [.figure, .place, .thing]
        var failures = 0
        for i in 0..<1000 {
            let kind = (0..<(1 + s.below(2))).map { _ in pieces[s.below(pieces.count)] }.joined(separator: " ")
            let trait = (0..<(s.below(5))).map { _ in pieces[s.below(pieces.count)] }.joined(separator: " ")
            let role = roles[s.below(3)]
            let k = KitDerive.derive(id: "e\(String(format: "%012x", i * 7919))", kind: kind, role: role, trait: trait)
            let a = StoryGate.admitKit(k)
            let formOK = KitHints.forms(for: role).contains(k.form)
            if !(a.why == nil && a.kit == k && Kit.parse(k.json) == k && formOK && k.trim != k.main) { failures += 1 }
        }
        check("K5 1,000 seeded kinds and traits all derive kits that pass rule 4a, suit the role and round trip", failures == 0)
    }

    // K6: hint rows and colour words
    do {
        let mule = KitDerive.derive(id: "e1", kind: "mule", role: .figure, trait: "stubborn")
        check("K6 the kind 'mule' gives a beast with the hint's shape, ears and tail", mule.form == "beast" && mule.parts["shape"] == "quadruped" && mule.parts["ears"] == "upright" && mule.parts["tail"] == "long")
        let plural = KitDerive.derive(id: "e1", kind: "mules", role: .figure, trait: "stubborn")
        check("K6 a plural kind finds its hint row", plural.form == "beast" && plural.parts["shape"] == "quadruped")
        let cart = KitDerive.derive(id: "e2", kind: "cart", role: .thing, trait: "squeaky")
        check("K6 the kind 'cart' gives an object with wheels, pulled by a beast, in kit form only (no named mule)", cart.form == "object" && cart.features == ["wheel"] && cart.pulledBy?.form == "beast" && cart.pulledBy?.pulledBy == nil && cart.isAdmitted)
        check("K6 a kind's words are matched anywhere in it ('ox cart')", KitDerive.derive(id: "e2", kind: "ox cart", role: .thing, trait: "squeaky").form == "object")
        let chapel = KitDerive.derive(id: "e3", kind: "chapel", role: .place, trait: "quiet")
        check("K6 the kind 'chapel' gives a building with a steeple", chapel.form == "building" && chapel.features.contains("steeple"))
        check("K6 a hint that does not suit the role is ignored", KitDerive.derive(id: "e4", kind: "mule", role: .place, trait: "x").form != "beast" && KitDerive.derive(id: "e4", kind: "cart", role: .figure, trait: "x").form != "object")
        let red = KitDerive.derive(id: "e5", kind: "stranger", role: .figure, trait: "a red coat and a green hat")
        check("K6 colour words in the trait set main and trim, in order", red.main == "red" && red.trim == "green")
        let gray = KitDerive.derive(id: "e5", kind: "stranger", role: .figure, trait: "gray as ash")
        check("K6 a synonym colour word maps to the palette (gray is grey)", gray.main == "grey" && gray.trim != "grey")
        let wagon = KitDerive.derive(id: "e6", kind: "wagon", role: .thing, trait: "painted purple")
        check("K6 a colour word beats the hint row's colour and the rest of the hint stands", wagon.main == "purple" && wagon.features == ["wheel"] && wagon.parts["top"] == "canvas")
        check("K6 every hint row yields an admitted kit for a role it suits", KitHints.rows.allSatisfy { row in
            let role: EntityRole = ["person", "beast"].contains(row.form) ? .figure : ["object", "light"].contains(row.form) ? .thing : .place
            let k = KitDerive.derive(id: "e7", kind: row.words[0], role: role, trait: "")
            return k.isAdmitted && k.form == row.form && row.parts.allSatisfy { k.parts[$0.key] == $0.value }
        })
        check("K6 the table holds about 25 rows and every colour word it knows is in the palette", (20...40).contains(KitHints.rows.count) && KitHints.colourWords.values.allSatisfy { StyleBible.kitColours.contains($0) })
        let crowd = (0..<3).map { KitDerive.crowd(beat: "b0000000000c1", index: $0) }
        check("K6 crowd kits are person kits, differ from each other and repeat for the same beat", crowd.allSatisfy { $0.form == "person" && $0.isAdmitted } && Set(crowd.map(\.json)).count == 3
              && crowd == (0..<3).map { KitDerive.crowd(beat: "b0000000000c1", index: $0) })
    }
}
