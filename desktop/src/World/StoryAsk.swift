// The ask writer (docs/design/story-engine.md 2.9 and 2.10, chunk 3.7): builds the story ask from the world and writes story-ask.json in the
// home (0600, through the same private write the status and view files use) for the mod to read. What goes in is chosen by `Spotlight`
// (JebSim); this file only reads the story's own tables: live entities (their story names), the currents (kind and strength), live gists,
// recent log summaries, the open thread and the theme. It reads no Slack name, no saved local name, no link between an entity and a
// current, and no raw fact. The app's story driver (StoryDirector.swift) calls it when the cadence says to ask.

import Foundation
import JebSim

extension World {
    var storyAskPath: String { home + "/story-ask.json" }

    /// Writes an ask for `slot` (am, pm or event) and returns its id; nil when the slot is unknown, the world is not writable or the file
    /// could not be written. The `story_ask` row is `written` and counts its first try.
    func writeStoryAsk(slot: String, now: Date, stamp: Date? = nil) -> String? {
        guard StoryStore.askSlots.contains(slot), homeIsOwned else { return nil }
        let at = Int64(now.timeIntervalSince1970)
        let read = withStory { s in
            (entities: s.liveEntities(), currents: s.askCurrents(), gists: s.interpretations().filter { $0.expiresAt > at }.map(\.gist),
             recent: s.recentLog(limit: Limits.recentMax), thread: s.openThread()?.title, theme: s.meta("theme") ?? "appalachian")
        }
        let id = StoryStore.newID("a")
        let input = SpotlightInput(
            entities: read.entities.map { SpotlightEntity(id: $0.id, kind: $0.kind, name: $0.name, role: $0.role, state: $0.state, anchor: $0.anchor, seenAt: Date(timeIntervalSince1970: Double($0.seenAt)), plugin: $0.plugin) },
            currents: read.currents.compactMap { c in CurrentKind(rawValue: c.kind).map { SpotlightCurrent(kind: $0, milli: c.milli, asOf: Date(timeIntervalSince1970: Double(c.asOf))) } },
            gists: read.gists, recent: read.recent, thread: read.thread, theme: read.theme, slot: slot, day: dateKey(of: now, calendar: Calendar.current), at: now, id: id, stamp: stamp)
        let bytes = Spotlight.build(input).bytes
        guard (try? withStory { try $0.insertAsk(id: id, day: input.day, slot: slot, madeAt: now) }) != nil else { return nil }
        guard writePrivate(path: storyAskPath, data: bytes) else {
            try? withStory { try $0.setAskState(id, "expired") }
            return nil
        }
        return id
    }
}
