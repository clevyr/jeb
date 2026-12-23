// The world adapter for the story's signals (docs/design/story-engine.md 2.7, chunk 3.3). It reads only anonymous counts from
// `raw_day`, grouped by plugin and kind, and turns them into `.connector` signals: a source kind (slack for the slack plugin),
// a count and a time. It never reads `e1`, a Slack name, a local name or any `raw_fact` text, and the signal has no field that
// could carry one. A plugin that is not a connector source (the sim's own facts) gives nothing.

import Foundation
import JebSim

enum StorySignals {
    /// The source kind a plugin's counts are filed under, or nil when the plugin is not a connector source.
    static func source(ofPlugin plugin: String) -> SourceKind? { plugin == "slack" ? .slack : nil }

    /// One `.connector` signal per plugin-and-kind group with activity since `sinceDay`, sorted by plugin then kind, stamped `now`.
    static func connectorSignals(_ story: StoryStore, sinceDay: String, now: Date) -> [Signal] {
        story.rawDayCounts(sinceDay: sinceDay).compactMap { row in
            source(ofPlugin: row.plugin).map { Signal(kind: .connector, source: $0, count: row.count, at: now) }
        }
    }
}
