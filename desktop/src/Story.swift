// The app's side of the story (the rules live in JebSim/Story): the settings read from the environment once, the state file
// choice, the bubble's 30-character wrap the story fits its lines to, the camp's look for an area, and the audit.

import Foundation
import JebSim

/// The sim's settings from the environment: story scale, where the story starts, a fixed hour.
func simConfigFromEnvironment(_ env: [String: String]) -> SimConfig {
    SimConfig(storyScale: Double(env["JEB_STORY_SCALE"] ?? "") ?? 1, placeSeed: env["JEB_PLACE"], placeSince: Double(env["JEB_PLACE_SINCE"] ?? ""),
              fixedHour: env["JEB_HOUR"].flatMap(Double.init))
}
let appSimConfig = simConfigFromEnvironment(env)

/// Where the thread state lives: JEB_STORY_PATH, else the Jeb home's story.json, and nowhere under JEB_BENCH.
func makeStoryStateStore() -> StoryStateStore {
    if let p = env["JEB_STORY_PATH"] { return StoryStateFile(path: p, homeDir: jebHome) }
    return env["JEB_BENCH"] == nil ? StoryStateFile(path: jebHome + "/story.json", homeDir: jebHome) : NullStoryStateStore()
}

/// The one story: the installed clock, the environment's settings, the state file, the bubble's wrap.
func makeStory(clock: SimClock = simClock, stateStore: StoryStateStore = makeStoryStateStore()) -> StorySystem {
    StorySystem(clock: clock, config: appSimConfig, stateStore: stateStore, textFit: BubbleTextFit())
}

extension StorySystem {
    /// The look of a camp whose record names this area key, when the area is read (else the camp is plain).
    func theme(forArea key: String?) -> AreaTheme? { key.flatMap { k in areas[k].map { AreaTheme(key: k, area: $0) } } }
}

// MARK: Audit (measuring only, JEB_BENCH with JEB_STORY_AUDIT=1)

extension StorySystem {
    /// Expands every line with the longest value of each slot and checks it wraps into two bubble lines of the font's own glyphs.
    static func audit(art: Art, areas: Areas = [:]) {
        func longest(_ l: [String]) -> String { l.max { $0.count < $1.count } ?? "" }
        let reasons = REASONS.values.flatMap { $0 }
        var lines = 0, bad = 0, lengthMax = 0
        func check(_ t: String, carry: String, tag: String) {
            let s = Slots(place: "Sourwood Bottom", from: "Sourwood Bottom", carry: carry, tod: "this afternoon", season: "winter", weather: "stormy",
                          dog: "Blue", reason: longest(reasons))
            let out = expand(t, s)
            lines += 1
            lengthMax = max(lengthMax, out.count)
            let wrapped = bubbleLines(out, chars: 30)
            let glyphs = out.allSatisfy { art.hasGlyph($0) }
            if wrapped.count > 2 || wrapped.contains(where: { $0.hasSuffix("..") }) || !glyphs || out.contains("{") {
                bad += 1
                print("audit: \(tag): \(out.count) chars \(glyphs ? "" : "(glyph) ")\(out)")
            }
        }
        for th in THREADS {
            for (i, st) in ([th.open] + th.mid + [th.close]).enumerated() {
                check(st.leave, carry: th.carry, tag: "\(th.id)#\(i) leave"); check(st.road, carry: th.carry, tag: "\(th.id)#\(i) road"); check(st.arrive, carry: th.carry, tag: "\(th.id)#\(i) arrive")
            }
        }
        for (i, st) in CODA.enumerated() { for t in [st.leave, st.road, st.arrive] { check(t, carry: "", tag: "coda#\(i)") } }
        for g in GOODBYES { check(g, carry: "", tag: "goodbye") }
        for w in WAYSIDES { for t in w.lines { check(t, carry: "", tag: "wayside \(w.act)") } }
        for r in reasons { check(r, carry: "", tag: "reason") }
        // The areas read from the store: each name, lore line and beat line fits the bubble and the font (a line that does not is never used).
        var areaLines = 0, areaBad = 0
        for (key, a) in areas.sorted(by: { $0.key < $1.key }) {
            let texts = [a.name] + a.lore + a.beats.map(\.line)
            for t in texts {
                areaLines += 1
                let wrapped = bubbleLines(t, chars: 30)
                let glyphs = t.allSatisfy { art.hasGlyph($0) }
                if wrapped.count > 2 || wrapped.contains(where: { $0.hasSuffix("..") }) || !glyphs || t.count > 64 {
                    areaBad += 1
                    print("audit: area \(key): \(t.count) chars \(glyphs ? "" : "(glyph) ")\(t)")
                }
            }
        }
        let names = Set((0..<2000).map { placeName("tok\($0)") })
        let longName = names.map(\.count).max() ?? 0
        print("audit: \(THREADS.count) threads, \(lines) lines, longest \(lengthMax) chars, \(bad) too long or off-font; \(names.count) distinct place names in 2000 tokens (longest \(longName)); \(WAYSIDES.count) waysides; \(areas.count) areas, \(areaLines) area lines, \(areaBad) too long or off-font")
    }
}
