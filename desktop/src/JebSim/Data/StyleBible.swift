// The style bible, version 1 (docs/design/story-engine.md section 3): data the gate enforces and only the builder changes.
// Today it holds the on-stage density cap and the look allowlist.

import Foundation

public enum StyleBible {
    public static let version = 1

    /// At most this many story beats are on stage at once (their time spans overlap).
    public static let maxOnStage = 2

    /// The looks a beat may carry: the stock supporting-cast sprites, taken from art/src/Characters.swift (visitorSprites and the
    /// animal sprites, which desktop/src/Cast.swift draws). Jeb and Blue are left out: they are never entities. The costume
    /// variants ("<name>--halloween") are the art side's own and are not looks a director can ask for. "hand-work-0" to
    /// "hand-work-5" are the six farm hand variants (`hands` in Characters.swift, LiveHand.look 0...5).
    public static let looks: Set<String> = [
        "hand-work", "hand-work-0", "hand-work-1", "hand-work-2", "hand-work-3", "hand-work-4", "hand-work-5",
        "opal", "cow", "revenuer", "bear", "turkey", "groundhog", "hen", "pup",
    ]
}
