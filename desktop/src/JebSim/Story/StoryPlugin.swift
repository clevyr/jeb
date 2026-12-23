// StoryPlugin: add-ons, the proposal sources that are not core (docs/design/story-engine.md 7, chunk 3.13). An add-on only proposes
// newcomers and beats, and they take the director's path (naming, Slack-name check, `StoryGate`, save). It is handed a value with
// no ask, Slack name, canon or store in it, so it can reach none of them. Core is not an add-on and cannot be disabled.
//
// Which add-ons are off is held by the `Canon` the host is given, in memory. Nothing in the app calls the host yet.
//
// Foundation only.

import Foundation

/// A live current as an add-on sees it: its kind and strength in thousandths, no id and no source.
public struct StoryPluginCurrent {
    public let kind: CurrentKind
    public let strength: Int
}

public struct StoryPluginContext {
    public let now: Date
    public let currents: [StoryPluginCurrent]
    /// The add-on's own entities, gone ones left out.
    public let entities: [CanonEntity]
}

public struct StoryPluginProposal {
    public var newcomers: [DirectorNewcomer]
    /// `who` and `place` name the add-on's own entities or its newcomers' refs.
    public var beats: [DirectorBeat]
    public init(newcomers: [DirectorNewcomer] = [], beats: [DirectorBeat] = []) { self.newcomers = newcomers; self.beats = beats }
}

public protocol StoryPlugin {
    var id: String { get }
    func propose(_ context: StoryPluginContext) -> StoryPluginProposal
}

public final class StoryPluginHost {
    public static let maxID = 64
    private let canon: Canon
    private var plugins: [StoryPlugin] = []

    public init(canon: Canon) { self.canon = canon }

    private func known(_ id: String) -> Bool { plugins.contains { $0.id == id } }

    /// Refuses "core", an empty id, one over 64 characters (the entity table's bound) and one already registered.
    @discardableResult
    public func register(_ plugin: StoryPlugin) -> Bool {
        let id = plugin.id
        guard id != "core", (1...Self.maxID).contains(id.unicodeScalars.count), !known(id) else { return false }
        plugins.append(plugin)
        return true
    }

    /// False, with nothing changed, for "core" or an id not registered.
    @discardableResult
    public func disable(_ id: String) -> Bool {
        guard known(id) else { return false }
        canon.sleep(plugin: id)
        return true
    }

    /// False for an id not registered; nothing wakes when the add-on is already on.
    @discardableResult
    public func enable(_ id: String, now: Date) -> Bool {
        guard known(id) else { return false }
        canon.wake(plugin: id, now: now)
        return true
    }

    /// Runs the enabled add-ons in the order registered and takes their proposals in, at most `Limits.newcomersPerRun` newcomers
    /// each. What happened, by add-on id.
    @discardableResult
    public func run(currents: Currents, fit: TextFit, slackHit: (String) -> Bool, now: Date) -> [String: ApplyResult] {
        var results: [String: ApplyResult] = [:]
        let live = currents.live(now: now).map { StoryPluginCurrent(kind: $0.kind, strength: currents.strength(of: $0.id, now: now)) }
        for plugin in plugins where !canon.off.contains(plugin.id) {
            let id = plugin.id
            let mine = canon.entities().filter { $0.plugin == id && $0.state != .gone }
            let proposal = plugin.propose(StoryPluginContext(now: now, currents: live, entities: mine))
            var out = ApplyResult()
            let source = ProposalSource.addon(id)
            let resolve = Director.enter(Array(proposal.newcomers.prefix(Limits.newcomersPerRun)), from: source, canon: canon, slackHit: slackHit, now: now, into: &out)
            Director.admit(proposal.beats, resolve: resolve, from: source, canon: canon, fit: fit, slackHit: slackHit, now: now, into: &out)
            results[id] = out
        }
        return results
    }
}
