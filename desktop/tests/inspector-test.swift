// D4: the dev story inspector's model (desktop/src/StoryInspector.swift, compiled with -D JEB_DEV_BUILD by run-inspector-test.sh)
// defaults to spoilers off and hides the plants; Sim.inspect passes the spoilers choice to the canon.
import Foundation
import JebSim

var failed = 0
func check(_ name: String, _ ok: Bool) { print("\(ok ? "PASS" : "FAIL")  \(name)"); if !ok { failed += 1 } }
struct Fit: TextFit { func lines(_ s: String) -> [String] { [s] } }

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "America/Chicago")!
let t0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 14, minute: 5))!
let entity = CanonEntity(id: "e00000000000a", role: .figure, name: "Hollis", kind: "fiddler", trait: "hums", look: "{}",
                         state: .here, anchor: true, daysSeen: 2, madeAt: t0.addingTimeInterval(-86_400), seenAt: t0)
let gist = Interpretation(id: "i00000000000b", currentID: "c-build", entityID: entity.id, gist: "the build runs long", author: .haiku,
                          at: t0, expiresAt: t0.addingTimeInterval(14 * 86_400))
let plant = Plant(id: "p00000000000c", author: .haiku, madeAt: t0, dueFrom: t0.addingTimeInterval(86_400), dueTo: t0.addingTimeInterval(2 * 86_400),
                  kind: "secret_cellar", targetEntity: entity.id, payload: "{\"hint\":\"under the barn\"}")
let am = t0.addingTimeInterval(-3 * 3600), pm = t0.addingTimeInterval(1800)
let input = InspectorInput(now: t0, skew: 3 * 3600,
                           canon: CanonInspection(entities: [entity], interpretations: [gist], plants: [plant]),
                           currents: "c-build 0.500\nc-chat 0.250",
                           asks: [InspectorAsk(id: "a00000000000d", slot: "am", state: "written", tries: 1, madeAt: am)],
                           outageDays: 1, outageFlag: false, dbBytes: 122_880, walBytes: 4_096,
                           todaySlots: [("am", am), ("pm", pm)], nextSlot: pm)

let model = StoryInspectorModel(input: input)
check("D4 the model starts with spoilers off", model.spoilers == false)
let off = model.lines(calendar: cal).joined(separator: "\n")
check("D4 spoilers off: no plant id, kind, target or payload is shown",
      !off.contains(plant.id) && !off.contains("secret_cellar") && !off.contains("under the barn"))
check("D4 spoilers off: the plants line says they are hidden", off.contains("plants: hidden (spoilers off)"))
check("D4 the entity, gist, ask, outage, sizes, clock and slots are shown",
      off.contains("Hollis") && off.contains("the build runs long") && off.contains("a00000000000d") && off.contains("outage 1 day")
      && off.contains("122880") && off.contains("4096") && off.contains("+3.0h") && off.contains("next slot 2026-12-21 14:35")
      && off.contains("c-build 0.500"))
var on = model
on.spoilers = true
let shown = on.lines(calendar: cal).joined(separator: "\n")
check("D4 spoilers on: the plant is listed", shown.contains(plant.id) && shown.contains("secret_cellar") && shown.contains("under the barn"))
check("D4 an input with no plants and spoilers on says none", !StoryInspectorModel(input: InspectorInput(now: t0, skew: 0,
      canon: CanonInspection(entities: [], interpretations: [], plants: []), currents: "", asks: [], outageDays: 0, outageFlag: false,
      dbBytes: 0, walBytes: 0, todaySlots: [], nextSlot: nil), spoilers: true).lines(calendar: cal).filter { $0 == "plants: none" }.isEmpty)

// SP4: the sprites are listed with whether each is hidden
var drawn = input
drawn.sprites = [InspectorSprite(id: entity.id, name: "Hollis", w: 8, h: 12, frames: 2, hidden: false),
                 InspectorSprite(id: "e00000000000e", name: "Ada", w: 6, h: 6, frames: 1, hidden: true)]
let listed = StoryInspectorModel(input: drawn).lines(calendar: cal)
check("SP4 the inspector lists each sprite, its size and whether it is hidden",
      listed.contains("sprites (2)") && listed.contains("  e00000000000a Hollis 8x12, 2 frame(s), shown") && listed.contains("  e00000000000e Ada 6x6, 1 frame(s), hidden"))

// E9: the next easter egg visit is a spoiler
var egged = input
egged.visit = EasterEggs.next(after: t0, seed: 7, calendar: cal)
let hush = StoryInspectorModel(input: egged).lines(calendar: cal), told = StoryInspectorModel(input: egged, spoilers: true).lines(calendar: cal)
let visitLines = told.filter { $0.hasPrefix("next visitor ") }
check("E9 spoilers off: nothing about a visitor, even when the input holds one", egged.visit != nil && hush == model.lines(calendar: cal))
check("E9 spoilers on: one line names the visitor and when it comes", visitLines.count == 1 && visitLines[0].contains("Macho Man Randy Cabbage 20"))
check("E9 spoilers on with no visit in reach says none", on.lines(calendar: cal).contains("next visitor none"))

// W-T4: the database soft warning, off at exactly 50 MB and on one byte over
func sized(_ bytes: Int64, wal: Int64 = 0) -> InspectorInput {
    InspectorInput(now: t0, skew: 0, canon: CanonInspection(entities: [], interpretations: [], plants: []), currents: "", asks: [],
                   outageDays: 0, outageFlag: false, dbBytes: bytes, walBytes: wal, todaySlots: [], nextSlot: nil)
}
let limit: Int64 = 50 * 1024 * 1024
let atLimit = sized(limit, wal: limit), over = sized(limit + 1)
check("W-T4 at exactly 50 MB the flag and line are off, whatever the wal holds",
      !atLimit.overLimit && !StoryInspectorModel(input: atLimit).lines(calendar: cal).contains { $0.hasPrefix("warning:") })
let warned = StoryInspectorModel(input: over).lines(calendar: cal)
let dbLine = warned.firstIndex { $0.hasPrefix("world.db") } ?? -1
check("W-T4 one byte over, the flag is on and the warning follows the world.db line",
      over.overLimit && warned.firstIndex { $0.hasPrefix("warning:") } == dbLine + 1 && warned.filter { $0.hasPrefix("warning:") }.count == 1)

let store = InMemoryCanonStore()
store.saveEntity(entity)
store.savePlant(plant)
let sim = Sim(clock: ManualSimClock(now: t0, calendar: cal), config: SimConfig(), stateStore: InMemoryStoryStateStore(), textFit: Fit(), canonStore: store)
check("D4 Sim.inspect with spoilers off lists no plants", sim.inspect(spoilers: false).plants.isEmpty && sim.inspect(spoilers: false).entities == [entity])
check("D4 Sim.inspect with spoilers on lists the plant", sim.inspect(spoilers: true).plants == [plant])
exit(failed == 0 ? 0 : 1)
