// Chunk 3.5 tests (StoryText, StoryGate, StyleBible), compiled with jebsim-test.swift by run-jebsim-test.sh. main.swift calls runGateTests.
import Foundation
import JebSim

func runGateTests(_ check: (String, Bool) -> Void) {
    // G-T1: the text sanitizer's vectors
    let good = "Orrin waves Jeb down to talk about the honey run."
    check("G-T1 a plain sentence passes", StoryText.check(good, max: 140) == nil)
    check("G-T1 sentence periods and commas pass", StoryText.check("A cart stopped by the road. Then it left, slowly!", max: 140) == nil)
    check("G-T1 empty", StoryText.check("", max: 140) == .empty)
    check("G-T1 blank is empty", StoryText.check("   ", max: 140) == .empty)
    check("G-T1 too long", StoryText.check(String(repeating: "a", count: 141), max: 140) == .tooLong)
    check("G-T1 exactly the max passes", StoryText.check(String(repeating: "a", count: 140), max: 140) == nil)
    for c in ["@", "#", "`", "<", ">", "{", "}", "\"", "\\"] {
        check("G-T1 excluded character \(c) is a charset fault", StoryText.check("a \(c) b", max: 140) == .charset)
    }
    check("G-T1 a non-ASCII character", StoryText.check("caf\u{e9} on the road", max: 140) == .charset)
    check("G-T1 an emoji", StoryText.check("hello \u{1F600}", max: 140) == .charset)
    check("G-T1 a control character", StoryText.check("a\tb", max: 140) == .charset)
    check("G-T1 a newline", StoryText.check("a\nb", max: 140) == .charset)
    check("G-T1 ://", StoryText.check("see http://x", max: 140) == .url)
    check("G-T1 www.", StoryText.check("try WWW.thing", max: 140) == .url)
    check("G-T1 a dotted name", StoryText.check("he sells at foo.com now", max: 140) == .url)
    check("G-T1 a dotted name with a hyphen", StoryText.check("my-shop.org", max: 140) == .url)
    check("G-T1 a period then a space is not a URL", StoryText.check("down the road. Then he left", max: 140) == nil)
    check("G-T1 an ellipsis is not a URL", StoryText.check("Wait...what", max: 140) == nil)
    check("G-T1 a one-letter tail is not a URL", StoryText.check("v1.5 or a.b", max: 140) == nil)
    check("G-T1 a banned word", StoryText.check("he had a Beer", max: 140) == .banned("beer"))
    check("G-T1 a banned word with a suffix", StoryText.check("the dogs were fighting", max: 140) == .banned("fight"))
    check("G-T1 a banned word at the end of a sentence", StoryText.check("What the hell.", max: 140) == .banned("hell"))
    check("G-T1 a banned word inside another word passes", StoryText.check("a shell and a hello and a class", max: 140) == nil)
    check("G-T1 timeWords is fixed", StoryText.timeWords == ["today", "tonight", "tomorrow", "yesterday", "soon", "later", "next", "someday", "morning", "afternoon", "evening", "night", "week", "weekend", "month", "year", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"])
    check("G-T1 futureWords is fixed", StoryText.futureWords == ["will", "gonna", "shall", "going to", "about to", "tomorrow", "tonight", "soon", "later", "next", "someday"])
    check("G-T1 timeWord finds a whole word, any case", StoryText.timeWord(in: "Come back TOMORROW, Jeb") == "tomorrow")
    check("G-T1 timeWord ignores a word that only contains one", StoryText.timeWord(in: "a nighttime nextdoor") == nil)
    check("G-T1 futureWord finds a phrase", StoryText.futureWord(in: "He is going to sell it") == "going to")
    check("G-T1 futureWord finds 'll", StoryText.futureWord(in: "I'll be back") == "'ll")
    check("G-T1 futureWord leaves the past alone", StoryText.futureWord(in: "He sold the jar and was going home") == nil)

    // G-T2: the Swift banned list equals the contract fixture's list
    if let repo = ProcessInfo.processInfo.environment["JEBSIM_REPO"],
       let ts = try? String(contentsOfFile: repo + "/mod/tests/fixtures/story-contract.ts", encoding: .utf8),
       let start = ts.range(of: "export const STORY_BANNED = ["),
       let end = ts.range(of: "]", range: start.upperBound..<ts.endIndex) {
        var words: [String] = []
        var cur: String?
        for ch in ts[start.upperBound..<end.lowerBound] {
            if ch == "'" { if let w = cur { words.append(w); cur = nil } else { cur = "" } }
            else if cur != nil { cur!.append(ch) }
        }
        check("G-T2 the Swift banned list equals STORY_BANNED in the contract fixture, in order", !words.isEmpty && words == StoryText.banned)
    } else {
        check("G-T2 the contract fixture is readable (JEBSIM_REPO)", false)
    }

    // G-T3: the Swift future and time words equal the contract fixture's lists. G-T4: StoryText agrees with each web address vector.
    if let repo = ProcessInfo.processInfo.environment["JEBSIM_REPO"],
       let ts = try? String(contentsOfFile: repo + "/mod/tests/fixtures/story-contract.ts", encoding: .utf8) {
        // the lines between the array's opening line and its closing "]"
        func body(_ name: String) -> [Substring] {
            let lines = ts.split(separator: "\n", omittingEmptySubsequences: false)
            guard let start = lines.firstIndex(where: { $0.hasPrefix("export const \(name)") }) else { return [] }
            return Array(lines[(start + 1)...].prefix { $0 != "]" })
        }
        // the single-quoted literals: every other piece between the quotes
        func quoted(_ s: Substring) -> [String] { s.split(separator: "'", omittingEmptySubsequences: false).enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) } }
        check("G-T3 the Swift future words equal STORY_FUTURE_WORDS in the contract fixture, in order", body("STORY_FUTURE_WORDS").flatMap(quoted) == StoryText.futureWords)
        check("G-T3 the Swift time words equal STORY_TIME_WORDS in the contract fixture, in order", body("STORY_TIME_WORDS").flatMap(quoted) == StoryText.timeWords)
        let vectors = body("STORY_URL_VECTORS").compactMap { line in quoted(line).first.map { (text: $0, isURL: line.hasSuffix(", true],")) } }
        check("G-T4 the web address vectors are read", vectors.contains { $0.isURL } && vectors.contains { !$0.isURL })
        for v in vectors {
            check("G-T4 web address \(v.isURL ? "yes" : "no"): \(v.text)", StoryText.check(v.text, max: 140) == (v.isURL ? .url : nil))
        }
    } else {
        check("G-T3 the contract fixture is readable (JEBSIM_REPO)", false)
    }

    // The gate's seams
    let t0 = Date(timeIntervalSince1970: 1_780_000_000)
    let fit = Fit30()
    let live = ["e1": "Orrin", "e2": "Mabel", "e3": "Wick"]
    func ctx(leaving: Set<String> = [], booked: [(cue: Cue, at: Date, duration: TimeInterval)] = [], live l: [String: String]? = nil) -> GateContext {
        GateContext(now: t0, live: l ?? live, leaving: leaving, fit: fit, booked: booked)
    }
    func beat(_ id: String, _ kind: BeatKind = .meet, who: [String] = ["e1"], cue: Cue = .road, at: Double = 0, duration: Double = 60,
              line: String = "Orrin waves Jeb down to talk about the honey run.", short: String = "Honey run, Jeb?", crowd: Int = 0, place: String? = nil, kits: [ProposalKit] = [],
              origin: ProposalOrigin = .haiku) -> BeatProposal {
        BeatProposal(id: id, kind: kind, who: who, cue: cue, at: t0.addingTimeInterval(at), duration: duration, line: line, short: short, crowd: crowd, origin: origin, place: place, kits: kits)
    }
    func why(_ r: GateResult, _ id: String) -> GateWhy? { r.rejected.first { $0.id == id }?.why }

    let ok = StoryGate.admit([beat("a")], ctx())
    check("G-G0 a clean beat is admitted", ok == GateResult(admitted: ["a"], rejected: [], fixes: []))

    // G-G1: the cue is free
    let g1 = StoryGate.admit([beat("a"), beat("b", at: 30), beat("c", cue: .arrive, at: 30), beat("d", at: 60)], ctx())
    check("G-G1 an overlapping beat on the same cue is rejected, another cue and a later start are free", g1.admitted == ["a", "c", "d"] && why(g1, "b") == .cueBusy)
    let g1b = StoryGate.admit([beat("a", at: 10)], ctx(booked: [(cue: .road, at: t0, duration: 60)]))
    check("G-G1 a booked beat holds its cue", why(g1b, "a") == .cueBusy)

    // G-G1a: the cue is free text, checked like the other text; rule 1 compares slots
    check("G-G1a a free cue is admitted", StoryGate.admit([beat("a", cue: Cue("by the creek"))], ctx()).admitted == ["a"])
    check("G-G1a a cue with a URL is rejected as cueText", why(StoryGate.admit([beat("a", cue: Cue("see http://x.com"))], ctx()), "a") == .cueText(.url))
    check("G-G1a an empty cue and a cue over 32 characters are rejected as cueText",
          why(StoryGate.admit([beat("a", cue: Cue(""))], ctx()), "a") == .cueText(.empty) && why(StoryGate.admit([beat("a", cue: Cue(String(repeating: "x", count: 33)))], ctx()), "a") == .cueText(.tooLong))
    check("G-G1a a cue with a banned word is banned", why(StoryGate.admit([beat("a", cue: Cue("the damn creek"))], ctx()), "a") == .banned("damn"))
    let g1c = StoryGate.admit([beat("a", cue: Cue("by the creek")), beat("b", cue: Cue("at the fence"), at: 30), beat("c", cue: .road, at: 30)], ctx())
    check("G-G1 two different stay cues overlapping are cueBusy (they share the stay slot); road with stay is admitted", g1c.admitted == ["a", "c"] && why(g1c, "b") == .cueBusy)
    check("G-G1 the camp and home cues are stay cues too", Cue.camp.slot == .stay && Cue.home.slot == .stay && Cue.road.slot == .road && Cue.arrive.slot == .arrive && Cue("by the creek").slot == .stay)

    // G-G2: every who is live
    let g2 = StoryGate.admit([beat("a", who: ["e1", "e9"]), beat("b", who: ["e2"], cue: .arrive)], ctx())
    check("G-G2 an unknown who is rejected, a live one admitted", g2.admitted == ["b"] && why(g2, "a") == .notLive("e9"))

    // G-G3: exactly one farewell per leaver
    let g3 = StoryGate.admit([beat("a", .farewell, who: ["e1"]), beat("b", .farewell, who: ["e1"], cue: .arrive), beat("c", .farewell, who: ["e2"], at: 100)], ctx(leaving: ["e1"]))
    check("G-G3 a second farewell for the same leaver is rejected", g3.admitted == ["a"] && why(g3, "b") == .secondFarewell("e1"))
    check("G-G3 a farewell for someone not leaving is rejected", why(g3, "c") == .notLeaving("e2"))
    let g3b = StoryGate.admit([beat("a", .meet, who: ["e1"])], ctx(leaving: ["e1"]))
    check("G-G3 a leaver with no farewell is not the gate's concern", g3b.admitted == ["a"])

    // G-G4a/b/c (rule 4, 3.10a): kits use the bible's vocabulary; a beat's cast stays within the caps; rests are grounded
    let hen = KitUpgrade.fromGrammar1("hen"), cow = KitUpgrade.fromGrammar1("cow")
    let dragon = Kit(form: "dragon", size: "m", main: "red", trim: "wood")
    let g4a = StoryGate.admit([beat("a", kits: [ProposalKit(entity: "e1", kit: hen)]), beat("b", cue: .arrive, kits: [ProposalKit(entity: "e1", kit: dragon)]),
                               beat("c", at: 100, kits: [ProposalKit(entity: "e1", kit: nil)]), beat("d", who: [], cue: .arrive, at: 100, kits: [])], ctx())
    check("G-G4a a kit in the vocabulary passes, one outside it or none is replaced (a derived kit is drawn), and the beat is admitted",
          g4a.admitted == ["a", "b", "c", "d"] && g4a.rejected.isEmpty && g4a.fixes == [GateFix(beat: "b", entity: "e1", why: .kitReplaced), GateFix(beat: "c", entity: "e1", why: .kitReplaced)])
    let g4aOrigins = [ProposalOrigin.haiku, .local, .addon].map { o in StoryGate.admit([beat("a", kits: [ProposalKit(entity: "e1", kit: dragon)], origin: o)], ctx()) }
    check("G-G4a the rule reads no origin: Haiku, local and an add-on proposals give equal results", g4aOrigins[0] == g4aOrigins[1] && g4aOrigins[1] == g4aOrigins[2] && g4aOrigins[0].fixes.count == 1)

    // No fixed counts (rule 4b is gone): a crowd of 12 and a place are admitted, and nothing says overDensity
    let g4b = StoryGate.admit([beat("a", who: ["e1", "e2"], crowd: 12, place: "e3")], ctx())
    check("G-G4b a crowd of 12 with two named and a place is admitted (no per-beat count is limited)", g4b.admitted == ["a"] && g4b.rejected.isEmpty)
    check("G-G4b the place of a beat must be live", why(StoryGate.admit([beat("a", place: "e9")], ctx()), "a") == .notLive("e9"))

    let airBeast = Kit(form: "beast", size: "s", main: "grey", trim: "white", parts: ["shape": "bird"], rests: .air("high"))
    var airPerson = KitUpgrade.fromGrammar1("hand-work"); airPerson.rests = .air("low")
    var onCart = KitUpgrade.fromGrammar1("hand-work"); onCart.rests = .on("e2")
    var onGone = KitUpgrade.fromGrammar1("hand-work"); onGone.rests = .on("e9")
    var onSelf = KitUpgrade.fromGrammar1("hand-work"); onSelf.rests = .on("e1")
    var cartKit = KitDerive.derive(id: "e2", kind: "cart", role: .thing, trait: ""); cartKit.rests = .ground
    func fix(_ kits: [ProposalKit], who: [String]) -> [GateFix] { StoryGate.admit([beat("a", who: who, kits: kits)], ctx()).fixes }
    check("G-G4c a bird may rest in the air (no fix)", fix([ProposalKit(entity: "e1", kit: airBeast)], who: ["e1"]).isEmpty)
    check("G-G4c a person in the air is grounded", fix([ProposalKit(entity: "e1", kit: airPerson)], who: ["e1"]) == [GateFix(beat: "a", entity: "e1", why: .grounded)])
    check("G-G4c on a thing in the same beat passes", fix([ProposalKit(entity: "e1", kit: onCart), ProposalKit(entity: "e2", kit: cartKit)], who: ["e1", "e2"]).isEmpty)
    check("G-G4c on a thing that is not in the beat, or on itself, is grounded",
          fix([ProposalKit(entity: "e1", kit: onGone)], who: ["e1"]) == [GateFix(beat: "a", entity: "e1", why: .grounded)] && fix([ProposalKit(entity: "e1", kit: onSelf)], who: ["e1"]) == [GateFix(beat: "a", entity: "e1", why: .grounded)])
    var onPerson = cartKit; onPerson.rests = .on("e3")
    check("G-G4c on a figure in the same beat is kept (any role may carry or be carried)", fix([ProposalKit(entity: "e2", kit: onPerson), ProposalKit(entity: "e3", kit: hen)], who: ["e2", "e3"]).isEmpty)
    var chainA = cartKit; chainA.rests = .on("e2")
    var chainB = cartKit; chainB.rests = .on("e3")
    let cycle = StoryGate.admit([beat("a", who: ["e2", "e3"], kits: [ProposalKit(entity: "e2", kit: chainB), ProposalKit(entity: "e3", kit: chainA)])], ctx()).fixes
    check("G-G4c two entities resting on each other are both grounded", cycle == [GateFix(beat: "a", entity: "e2", why: .grounded), GateFix(beat: "a", entity: "e3", why: .grounded)])
    // a three-link chain: lantern on crate on cart, cart on the ground, all kept
    let live4 = ["e1": "Orrin", "e2": "Mabel", "e3": "Wick", "e4": "Tess"]
    var lantern = cartKit; lantern.rests = .on("e2")
    var crate = cartKit; crate.rests = .on("e3")
    let cart = cartKit
    let three = StoryGate.admit([beat("a", who: ["e1", "e2"], place: "e3", kits: [ProposalKit(entity: "e1", kit: lantern), ProposalKit(entity: "e2", kit: crate), ProposalKit(entity: "e3", kit: cart)])], ctx(live: live4)).fixes
    check("G-G4c a chain of three (lantern on crate on cart, the cart on the ground) is kept whole", three.isEmpty)
    func at(_ k: Kit, _ r: Kit.Rests) -> Kit { var m = k; m.rests = r; return m }
    let ground3 = StoryGate.ground(["a": at(lantern, .on("b")), "b": at(crate, .on("c")), "c": cart], members: ["a", "b", "c"])
    check("G-G4c ground(): the chain keeps its on: links", ground3.grounded.isEmpty && ground3.kits["a"]?.rests == .on("b") && ground3.kits["b"]?.rests == .on("c"))
    let tail = StoryGate.ground(["a": at(cart, .on("b")), "b": at(cart, .on("c")), "c": at(cart, .on("b"))], members: ["a", "b", "c"])
    check("G-G4c ground(): every member of a cycle is grounded, and so is a tail that runs into it", tail.grounded == ["a", "b", "c"])
    let missing = StoryGate.ground(["a": at(cart, .on("b")), "b": at(cart, .on("zz"))], members: ["a", "b"])
    check("G-G4c ground(): a target that is not in the beat grounds its holder and whatever rests on that holder", missing.grounded == ["a", "b"])
    let noKit = StoryGate.ground(["a": at(cart, .on("b"))], members: ["a", "b"])
    check("G-G4c ground(): a target in the beat with no kit grounds the holder", noKit.grounded == ["a"])
    let onPlace = StoryGate.admit([beat("a", who: ["e1"], place: "e2", kits: [ProposalKit(entity: "e1", kit: onCart), ProposalKit(entity: "e2", kit: cartKit)])], ctx()).fixes
    check("G-G4c on: the beat's place is kept", onPlace.isEmpty)
    check("G-G4c the pure helpers: admitKit grounds air for a person, and ground() keeps a legal rest",
          StoryGate.admitKit(airPerson).kit?.rests == .ground && StoryGate.admitKit(airPerson).why == .grounded && StoryGate.admitKit(cow).why == nil
          && StoryGate.ground(["e1": airBeast], members: ["e1"]).grounded.isEmpty)

    // G-G5: text fits
    let g5 = StoryGate.admit([
        beat("a", short: "aaaaaaaaaaaaaaa bbbbbbbbbbbbbbb ccccccccccccccc"),
        beat("b", cue: .arrive, short: "A" + String(repeating: "b", count: 48)),
        beat("c", at: 100, line: String(repeating: "word ", count: 29)),
        beat("d", cue: .arrive, at: 100, line: "He sells at foo.com"),
        beat("e", at: 200, short: ""),
        beat("f", cue: .arrive, at: 200, short: "Orrin said hello to everyone twice today"),
        beat("g", at: 300, short: String(repeating: "x", count: 40)),
        beat("h", cue: .arrive, at: 300, short: "Orrin  waves"),
    ], ctx())
    check("G-G5 a single word longer than a bubble line is rejected", why(g5, "g") == .shortWontFit)
    check("G-G5 a short over 48 is rejected", why(g5, "b") == .shortText(.tooLong))
    check("G-G5 a line over 140 is rejected", why(g5, "c") == .lineText(.tooLong))
    check("G-G5 a URL in a line is rejected", why(g5, "d") == .lineText(.url))
    check("G-G5 an empty short is rejected", why(g5, "e") == .shortText(.empty))
    check("G-G5 a short that wraps cleanly in two lines is admitted", g5.admitted.contains("f") && g5.admitted.contains("h"))
    check("G-G5 a 47 character short that needs three bubble lines is rejected", why(g5, "a") == .shortWontFit)

    // G-G6: a teaser names no live entity and has no time word
    let teaser = { (id: String, line: String, short: String, cue: Cue, at: Double) in beat(id, .teaser, who: [], cue: cue, at: at, line: line, short: short) }
    let g6 = StoryGate.admit([
        teaser("a", "Something stirs beyond the ridge.", "Odd stirring", .road, 0),
        teaser("b", "Something about mabel stirs.", "Odd stirring", .arrive, 0),
        teaser("c", "A cart rolls in at night.", "Odd stirring", .road, 100),
        teaser("d", "Something stirs beyond the ridge.", "Odd stirring", .arrive, 100),
    ], ctx())
    check("G-G6 a vague teaser is admitted", g6.admitted.contains("a") && g6.admitted.contains("d"))
    check("G-G6 a teaser naming a live entity, any case, is rejected", why(g6, "b") == .teaserNamesEntity("Mabel"))
    check("G-G6 a teaser with a time word is rejected", why(g6, "c") == .teaserTimeWord("night"))
    let g6b = StoryGate.admit([beat("a", .meet, line: "Orrin waves, and Mabel nods. Come back tomorrow.", short: "Hi, Mabel")], ctx())
    check("G-G6 a non-teaser may name entities and time words (the future rule still applies)", why(g6b, "a") == .futureTense("tomorrow"))
    let g6c = StoryGate.admit([beat("a", .moment, who: ["e1"], line: "Orrin waved at Mabel this morning.", short: "Morning, Mabel")], ctx())
    check("G-G6 a non-teaser may name entities and time words", g6c.admitted == ["a"])

    // G-G7: past or present only
    let g7 = StoryGate.admit([
        beat("a", line: "Orrin will sell honey on the road."),
        beat("b", cue: .arrive, short: "Honey soon, Jeb"),
        beat("c", at: 100, line: "Orrin is going to sell honey."),
        beat("d", cue: .arrive, at: 100, line: "Orrin sold honey, and Jeb waves."),
        beat("e", at: 200, line: "Orrin said he'll sell honey."),
    ], ctx())
    check("G-G7 a future word in the line is rejected", why(g7, "a") == .futureTense("will"))
    check("G-G7 a future word in the short is rejected", why(g7, "b") == .futureTense("soon"))
    check("G-G7 a future phrase is rejected", why(g7, "c") == .futureTense("going to"))
    check("G-G7 past and present are admitted", g7.admitted == ["d"])
    check("G-G7 a contraction of will is rejected", why(g7, "e") == .futureTense("'ll"))

    // G-G8: the safe-for-work denylist
    let g8 = StoryGate.admit([beat("a", line: "Orrin brought a bottle of Bourbon."), beat("b", cue: .arrive, short: "Damn fine"), beat("c", at: 100)], ctx())
    check("G-G8 a banned word in the line is rejected", why(g8, "a") == .banned("bourbon"))
    check("G-G8 a banned word in the short is rejected", why(g8, "b") == .banned("damn"))
    check("G-G8 a clean beat is admitted", g8.admitted == ["c"])

    // G-G9: on-stage density
    check("G-G9 the bible allows two beats on stage", StyleBible.maxOnStage == 2 && StyleBible.version == 2)
    let g9 = StoryGate.admit([beat("a", cue: .arrive, at: 50)], ctx(booked: [(cue: .road, at: t0, duration: 100), (cue: .road, at: t0, duration: 100)]))
    check("G-G9 a third overlapping beat is rejected", why(g9, "a") == .crowded)
    let g9b = StoryGate.admit([beat("a", cue: .arrive, at: 200)], ctx(booked: [(cue: .road, at: t0, duration: 100), (cue: .road, at: t0, duration: 100)]))
    check("G-G9 the same beat after they end is admitted", g9b.admitted == ["a"])
    let g9c = StoryGate.admit([beat("a", cue: .arrive, at: 50)], ctx(booked: [(cue: .road, at: t0, duration: 100)]))
    check("G-G9 a second beat on the other cue is admitted", g9c.admitted == ["a"])

    // G-G10: priority
    let g10 = StoryGate.admit([
        beat("t", .teaser, who: [], line: "Something stirs beyond the ridge.", short: "Odd stirring"),
        beat("s", .setpiece),
        beat("m", .moment),
        beat("h", .thread),
        beat("e", .meet),
        beat("f", .farewell),
    ], ctx(leaving: ["e1"]))
    check("G-G10 the farewell wins the cue", g10.admitted == ["f"] && g10.rejected.map { $0.id } == ["e", "h", "m", "s", "t"])
    let g10b = StoryGate.admit([beat("r", .return, at: 0), beat("e", .meet, at: 0), beat("h", .thread, at: 0)], ctx())
    check("G-G10 meet, then return, then thread", g10b.admitted == ["e"] && g10b.rejected.map { $0.id } == ["r", "h"])
    let g10c = StoryGate.admit([beat("z", at: 0), beat("a", at: 0), beat("y", at: -10)], ctx())
    check("G-G10 within a kind the earlier start wins, then the id", g10c.admitted == ["y"] && g10c.rejected.map { $0.id } == ["a", "z"])
    let g10d = StoryGate.admit([beat("z", at: 0), beat("a", at: 0)], ctx())
    check("G-G10 equal starts break on the id", g10d.admitted == ["a"])
    let g10e = StoryGate.admit([beat("e", .meet, at: 0), beat("t", .teaser, who: [], cue: .arrive, at: 0, line: "Something stirs beyond the ridge.", short: "Odd stirring"), beat("m", .moment, cue: .arrive, at: 0)], ctx(booked: [(cue: .road, at: t0, duration: 100)]))
    check("G-G10 a lower-ranked proposal loses the cue to a higher-ranked one: the moment takes it before the teaser", g10e.admitted == ["m"] && why(g10e, "e") == .cueBusy && why(g10e, "t") == .cueBusy)

    // G-G11: origin is never read
    let batch = { (o: ProposalOrigin) -> GateResult in
        StoryGate.admit([beat("a", kits: [ProposalKit(entity: "e1", kit: dragon)], origin: o), beat("b", cue: .arrive, line: "Orrin will sell honey.", origin: o), beat("c", who: ["e9"], at: 100, origin: o),
                         beat("d", .teaser, who: [], cue: .arrive, at: 100, line: "Mabel is near.", short: "Hmm", origin: o)], ctx())
    }
    let fromHaiku = batch(.haiku), fromLocal = batch(.local), fromAddon = batch(.addon)
    let equal: Bool = fromHaiku == fromLocal && fromLocal == fromAddon
    let shape: Bool = fromHaiku.admitted == ["a"] && fromHaiku.rejected.count == 3
    check("G-G11 the same proposals from Haiku, local and an add-on give equal results", equal && shape)

    // StyleBible
    check("G-B1 the bible is version 2: the stock look allowlist is gone, the kit vocabulary and the caps are in", StyleBible.version == 2 && StyleBible.kitForms.count == 7 && StyleBible.kitSizes == ["l", "m", "s"])
}
