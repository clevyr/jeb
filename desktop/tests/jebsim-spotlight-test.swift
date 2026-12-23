// Chunk 3.7 tests for Spotlight (A1, A4), compiled with jebsim-test.swift by run-jebsim-test.sh. main.swift calls runSpotlightTests.
import Foundation
import JebSim

/// The ask contract's bytes: the one-line literal after `STORY_ASK_CONTRACT =` in the fixture, its trailing `\n` escape turned into a newline.
func askContractBytes() -> Data? {
    guard let repo = ProcessInfo.processInfo.environment["JEBSIM_REPO"],
          let ts = try? String(contentsOfFile: repo + "/mod/tests/fixtures/story-contract.ts", encoding: .utf8),
          let line = ts.components(separatedBy: "\n").first(where: { $0.hasPrefix("  '{\"at\":") && $0.hasSuffix("\\n'") }) else { return nil }
    return Data((String(line.dropFirst(3).dropLast(3)) + "\n").utf8)
}

func runSpotlightTests(_ check: (String, Bool) -> Void) {
    let at = Date(timeIntervalSince1970: 1_780_000_000)
    func person(_ id: String, _ name: String, state: String = "here", anchor: Bool = false, seen: Double = 0, kind: String = "peddler") -> SpotlightEntity {
        SpotlightEntity(id: id, kind: kind, name: name, role: "figure", state: state, anchor: anchor, seenAt: Date(timeIntervalSince1970: seen))
    }
    func input(entities: [SpotlightEntity] = [], currents: [SpotlightCurrent] = [], gists: [String] = [], recent: [String] = [], thread: String? = nil) -> SpotlightInput {
        SpotlightInput(entities: entities, currents: currents, gists: gists, recent: recent, thread: thread, theme: "appalachian", slot: "am", day: "2026-12-15", at: at, id: "a0123456789ab")
    }

    // A1: the contract's inputs give the contract's bytes
    let contract = SpotlightInput(entities: [person("e0123456789ab", "Orrin")],
                                  currents: [SpotlightCurrent(kind: .busy, milli: 700, asOf: at), SpotlightCurrent(kind: .quiet, milli: 200, asOf: at)],
                                  gists: ["a stranger asked about the weather"], recent: ["Orrin sold a jar of honey on the road"], thread: "the honey run",
                                  theme: "appalachian", slot: "am", day: "2026-12-15", at: at, id: "a0123456789ab")
    if let want = askContractBytes() {
        check("A1 the ask bytes equal STORY_ASK_CONTRACT", Spotlight.build(contract).bytes == want)
    } else {
        check("A1 the contract fixture is readable (JEBSIM_REPO)", false)
    }
    check("A1 no thread gives an empty thread, the key kept", String(decoding: Spotlight.build(input()).bytes, as: UTF8.self).contains("\"thread\":\"\""))
    let odd = Spotlight.build(input(recent: ["a \"quoted\" back\\slash\ttab\nline \u{1}ctl caf\u{e9}"]))
    let oddText = String(decoding: odd.bytes, as: UTF8.self)
    check("A1 strings are escaped (quote, backslash, tab, newline, control) and valid JSON", oddText.contains("\\\"quoted\\\" back\\\\slash\\ttab\\nline \\u0001ctl caf\u{e9}")
          && (try? JSONSerialization.jsonObject(with: odd.bytes)) != nil)
    var stamped = contract
    stamped.stamp = at.addingTimeInterval(-3 * 86_400)
    let plain = Spotlight.build(contract).ask, withStamp = Spotlight.build(stamped).ask
    check("A1b a stamp sets only `at`; the currents still fade at the sim time", withStamp.at == 1_779_740_800 && withStamp.currents == plain.currents && withStamp.day == plain.day)
    check("A1 keys are sorted and the bytes end with a newline", oddText.hasSuffix("\n") && oddText.hasPrefix("{\"at\":1780000000,\"cast\":[],\"currents\":[],\"day\":"))

    // Ranking: state (here and new, dormant, leaving), anchors, most recently seen, id. Gone is never listed.
    let ranked = Spotlight.build(input(entities: [
        person("e000000000006", "Six", state: "leaving", anchor: true, seen: 900),
        person("e000000000005", "Five", state: "dormant", anchor: true, seen: 500),
        person("e000000000004", "Four", state: "here", seen: 100),
        person("e000000000003", "Three", state: "new", seen: 300),
        person("e000000000002", "Two", state: "here", anchor: true, seen: 100),
        person("e000000000001", "One", state: "here", anchor: true, seen: 100),
        person("e000000000009", "Nine", state: "gone", anchor: true, seen: 999),
    ])).ask.cast.map(\.name)
    check("A1 the cast is ranked by state, anchor, last seen, id; gone is left out", ranked == ["One", "Two", "Three", "Four", "Five", "Six"])

    // Currents fade to `at`, those under the faded floor drop, the strongest eight stay, ties by kind.
    let day = 86_400.0
    let cs = Spotlight.build(input(currents: [
        SpotlightCurrent(kind: .busy, milli: 800, asOf: at.addingTimeInterval(-CurrentKind.busy.halfLife)),     // one half-life: 400
        SpotlightCurrent(kind: .quiet, milli: 400, asOf: at),
        SpotlightCurrent(kind: .late, milli: 60, asOf: at.addingTimeInterval(-CurrentKind.late.halfLife)),      // 30: under the floor
        SpotlightCurrent(kind: .away, milli: 300, asOf: at.addingTimeInterval(day)),                            // time backwards: unchanged
    ])).ask.currents.map { "\($0.kind):\($0.strength)" }
    check("A1 currents are faded to the ask time, the faded dropped, ties by kind", cs == ["busy:400", "quiet:400", "away:300"])

    // A4: oversize input is capped, within the byte limit, identical over two runs
    let big = input(entities: (0..<40).map { person(String(format: "e%012x", $0), "Name \(String(repeating: "x", count: 8))\($0)", seen: Double($0)) },
                    currents: CurrentKind.allCases.map { SpotlightCurrent(kind: $0, milli: 900, asOf: at) },
                    gists: (0..<30).map { "gist number \($0) " + String(repeating: "g", count: 20) },
                    recent: (0..<50).map { "log row \($0) " + String(repeating: "r", count: 60) }, thread: "the long road")
    let one = Spotlight.build(big), two = Spotlight.build(big)
    check("A4 an oversize input stays within 6144 bytes", one.bytes.count <= Limits.askMaxBytes && one.bytes.count > 0)
    check("A4 the same input gives the same bytes", one.bytes == two.bytes)
    check("A4 the caps hold: 12 cast, 12 do-not-repeat, 6 recent", one.ask.cast.count == 12 && one.ask.doNotRepeat.count == 12 && one.ask.recent.count == 6)
    check("A4 the newest rows are kept", one.ask.recent.last == "log row 49 " + String(repeating: "r", count: 60) && one.ask.doNotRepeat.last?.hasPrefix("gist number 29") == true)

    // A4 trim order: oldest recent, then oldest do-not-repeat, then lowest-ranked cast, then weakest current; one item at a time.
    let small = input(entities: (0..<4).map { person(String(format: "e%012x", $0), "Person\($0)", seen: Double(10 - $0)) },
                      currents: [SpotlightCurrent(kind: .busy, milli: 900, asOf: at), SpotlightCurrent(kind: .quiet, milli: 500, asOf: at), SpotlightCurrent(kind: .late, milli: 300, asOf: at)],
                      gists: ["gist a", "gist b", "gist c"], recent: ["row a", "row b", "row c"], thread: "t")
    let full = Spotlight.build(small).bytes.count
    var sawEvery = true, order = true, previous = (3, 3, 4, 3)
    var suffixOK = true
    for limit in stride(from: full, through: 60, by: -1) {
        let r = Spotlight.build(small, maxBytes: limit)
        let n = (r.ask.recent.count, r.ask.doNotRepeat.count, r.ask.cast.count, r.ask.currents.count)
        if r.bytes.count > limit && !(n.0 == 0 && n.1 == 0 && n.2 == 0 && n.3 == 0) { sawEvery = false }
        if n.0 > previous.0 || n.1 > previous.1 || n.2 > previous.2 || n.3 > previous.3 { order = false }
        let removed = (previous.0 - n.0) + (previous.1 - n.1) + (previous.2 - n.2) + (previous.3 - n.3)
        if removed > 1 { order = false }                                  // one item at a time per byte step is not guaranteed, but never more than one per re-measure
        if (n.1 < 3 && n.0 > 0) || (n.2 < 4 && (n.0 > 0 || n.1 > 0)) || (n.3 < 3 && (n.0 > 0 || n.1 > 0 || n.2 > 0)) { order = false }
        if r.ask.recent != Array(["row a", "row b", "row c"].suffix(n.0)) || r.ask.doNotRepeat != Array(["gist a", "gist b", "gist c"].suffix(n.1)) { suffixOK = false }
        if r.ask.cast.map(\.name) != Array(["Person0", "Person1", "Person2", "Person3"].prefix(n.2)) { suffixOK = false }
        if r.ask.currents.map(\.kind) != Array(["busy", "quiet", "late"].prefix(n.3)) { suffixOK = false }
        previous = n
    }
    check("A4 every trimmed ask fits (or nothing is left to trim)", sawEvery)
    check("A4 trim order: recent, then do-not-repeat, then cast, then currents, one item at a time", order)
    check("A4 the oldest goes first; the lowest-ranked cast and weakest current go first", suffixOK)
}
