// The local director's words as data (docs/design/story-engine.md 2.2, chunk 3.6): the gists it can give a current, the cast it can
// make for each kind of current, and the line templates for the beats it plans. Every line is built from this fixed vocabulary; no
// model call and no network. A template has a full line (140 characters or fewer) and a short bubble line (48 or fewer), and may use
// two slots: {name} (an entity's name, up to 24 characters) and {kind} (its kind). The short lines keep to 24 characters besides the
// name, so a filled short always wraps into two bubble lines, and no line uses a future word, a time word or a banned word: the gate
// (StoryGate) checks all of this again for every beat, and test L4 runs every template through it.
// Tone matches StoryFiller: plain Appalachian farm talk, past and present tense only.

import Foundation

/// A full line and its bubble line, with {name} and {kind} slots.
public struct LocalLine: Equatable {
    public let line: String
    public let short: String
    public init(_ line: String, _ short: String) { self.line = line; self.short = short }

    /// The line with its slots filled.
    public func filled(name: String, kind: String) -> LocalLine {
        func fill(_ s: String) -> String { s.replacingOccurrences(of: "{name}", with: name).replacingOccurrences(of: "{kind}", with: kind) }
        return LocalLine(fill(line), fill(short))
    }
}

/// What to make an entity from: a role, a kind and a trait (never a name; `Naming` gives that, and `KitDerive` gives the kit).
public struct CastRow: Equatable {
    public let role: EntityRole
    public let kind: String
    public let trait: String
    public init(_ role: EntityRole, _ kind: String, _ trait: String) { self.role = role; self.kind = kind; self.trait = trait }
}

public enum StoryLocalPool {
    /// What a director may decide a current means, six or more for each kind, 48 characters or fewer, sharing few words with each other.
    public static func gists(_ kind: CurrentKind) -> [String] {
        switch kind {
        case .busy: return ["everybody's elbow-deep in work", "chores stacked higher than the haymow", "hands are full and the day is short",
                            "the farm hums like a hive", "no time to sit a spell", "the plow ain't stopped since sunup"]
        case .quiet: return ["a hush has settled over the place", "the porch is still and the dog is dozin'", "nothin' stirs but the creek",
                             "slow and easy, like molasses", "only the crickets keep working", "a long breath between chores"]
        case .late: return ["somebody burned the lamp down low", "the lantern's lit past bedtime", "an owl keeps the watch",
                            "work ran well past supper", "the barn light never went out", "the stars caught up with the chores"]
        case .away: return ["the lane's been empty a good while", "folks are off beyond the ridge", "a gate stands open and nobody's home",
                            "the swing sways by itself", "somebody's overdue for supper", "the road took a few folks away"]
        case .together: return ["company's gathered on the porch", "two heads are better than one at the fence", "neighbors swapped stories by the stove",
                                "a crowd came to share the work", "folks stand shoulder to shoulder", "plenty of friendly faces around"]
        case .change: return ["the wind's shifted and so has the plan", "somethin' new is takin' root", "old ways make room for new ones",
                              "a fresh furrow in another field", "the weathervane swung around", "folks moved on to a brand new job"]
        case .chatter: return ["the whole holler is talkin'", "word travels quick down the lane", "gossip's flyin' like sparrows",
                               "news keeps comin' over the fence", "the party line is busy again", "everyone's got a tale to tell"]
        }
    }

    /// The entities the local director can make for a kind of current, in the order it tries them (a kind is two or more).
    public static func cast(_ kind: CurrentKind) -> [CastRow] {
        switch kind {
        case .busy: return [CastRow(.figure, "hired hand", "works from sunup to dark"), CastRow(.figure, "tinker", "fixes what the farm breaks")]
        case .quiet: return [CastRow(.figure, "fisherman", "patient as a still pond"), CastRow(.place, "spring", "cool, clear and easy to miss")]
        case .late: return [CastRow(.figure, "lamplighter", "keeps the lantern burning"), CastRow(.thing, "lantern", "burns low and steady")]
        case .away: return [CastRow(.figure, "drover", "walks the long road home"), CastRow(.place, "crossroads", "where the folks all pass through")]
        case .together: return [CastRow(.figure, "neighbor", "always brings a covered dish"), CastRow(.figure, "fiddler", "plays for whoever listens")]
        case .change: return [CastRow(.figure, "peddler", "sells whatever the road provides"), CastRow(.thing, "weathervane", "points wherever the wind says")]
        case .chatter: return [CastRow(.figure, "postmaster", "knows everybody's business"), CastRow(.figure, "storyteller", "spins a yarn out of nothin'")]
        }
    }

    /// The templates for a beat kind about an entity of a role (meet, moment, farewell and return; three or more of each).
    public static func lines(_ beat: BeatKind, role: EntityRole) -> [LocalLine] {
        switch (beat, role) {
        case (.meet, .figure): return [
            LocalLine("{name}, a {kind}, wandered up the lane and tipped a hat to Jeb.", "{name} tips a hat."),
            LocalLine("Jeb met {name} by the gate. A {kind}, and friendly as a pup.", "Jeb meets {name}."),
            LocalLine("A {kind} named {name} stopped to talk crops and weather.", "{name} stops to chat."),
            LocalLine("{name} the {kind} came by with a nod and a wave for Jeb.", "{name} waves hello."),
            LocalLine("Folks say {name} is a {kind} worth knowin'. Jeb agrees.", "{name} came by.")]
        case (.moment, .figure): return [
            LocalLine("{name} leaned on the fence and watched the work go by.", "{name} watches the work."),
            LocalLine("{name} shared a jar of preserves with Jeb on the porch.", "{name} shares preserves."),
            LocalLine("{name} the {kind} hummed an old tune while the farm worked.", "{name} hums a tune."),
            LocalLine("{name} swapped a tall tale with Jeb about a runaway hen.", "{name} tells a tall tale."),
            LocalLine("{name} stopped to fix a loose board on the gate.", "{name} fixes the gate.")]
        case (.farewell, .figure): return [
            LocalLine("{name} the {kind} packed a bundle and waved Jeb goodbye.", "{name} says goodbye."),
            LocalLine("{name} tipped a hat to Jeb one last time and headed down the road.", "{name} heads down the road."),
            LocalLine("The road called {name} the {kind}, and off went a friend.", "{name} moves on."),
            LocalLine("{name} left a wave at the gate and kept walkin'.", "{name} walks on.")]
        case (.return, .figure): return [
            LocalLine("{name} the {kind} turned up the lane again, grinnin' wide.", "{name} is back."),
            LocalLine("Look who's back: {name}, with a story to tell Jeb.", "{name} came back."),
            LocalLine("{name} strolled back to the farm like no time had passed.", "{name} strolls back in.")]
        case (.meet, .place): return [
            LocalLine("Jeb found {name}, a {kind} tucked in the hills.", "Jeb finds {name}."),
            LocalLine("{name} is a {kind} worth the walk, and Jeb walked it.", "Jeb visits {name}."),
            LocalLine("A path led Jeb to {name}, a quiet {kind}.", "A path to {name}.")]
        case (.moment, .place): return [
            LocalLine("{name} sat quiet in the sun, the way a {kind} does.", "{name} sits quiet."),
            LocalLine("Jeb passed {name} and stopped to look around.", "Jeb passes {name}."),
            LocalLine("Birds were busy all around {name}.", "Birds visit {name}.")]
        case (.farewell, .place): return [
            LocalLine("Jeb took a last look at {name} and moved along.", "Jeb leaves {name}."),
            LocalLine("{name} faded into the hills behind Jeb.", "{name} fades away."),
            LocalLine("The trail to {name} grew over, and Jeb let it go.", "The trail grows over.")]
        case (.return, .place): return [
            LocalLine("Jeb found his way back to {name}, same as ever.", "Jeb is back at {name}."),
            LocalLine("{name} was just where Jeb left it.", "{name} is still there."),
            LocalLine("The path to {name} opened up again.", "{name} again.")]
        case (.meet, .thing): return [
            LocalLine("Jeb found {name}, a {kind} with some stories in it.", "Jeb finds {name}."),
            LocalLine("{name} turned up in the barn, a fine old {kind}.", "{name} turns up."),
            LocalLine("Someone left {name} on the porch, a {kind} for all.", "{name} on the porch.")]
        case (.moment, .thing): return [
            LocalLine("Jeb gave {name} a good polish and set it by the door.", "Jeb polishes {name}."),
            LocalLine("{name} sat in a patch of sun, a faithful {kind}.", "{name} sits in the sun."),
            LocalLine("The dog sniffed at {name} and went on about its day.", "Blue sniffs {name}.")]
        case (.farewell, .thing): return [
            LocalLine("Jeb wrapped {name} in a cloth and put it away.", "{name} is put away."),
            LocalLine("Someone carried {name} down the road, gone for good.", "{name} is carried off."),
            LocalLine("{name} went off in a wagon bound somewhere else.", "{name} goes off.")]
        case (.return, .thing): return [
            LocalLine("{name} turned up again under a pile of burlap.", "{name} turns up again."),
            LocalLine("Jeb found {name} right where it was never supposed to be.", "{name} is found."),
            LocalLine("{name} came home in the back of a wagon.", "{name} comes home.")]
        default: return []
        }
    }

    /// A catch-up with nothing else to tell (3.11): a quiet spell, with no cast.
    public static let quietLines: [LocalLine] = [
        LocalLine("It was quiet while you were gone. Jeb minded the fence and the dog dozed.", "All quiet while you were gone."),
        LocalLine("The hens ran the yard and Jeb held down the porch while you were gone.", "Jeb held down the porch."),
        LocalLine("Jeb patched a bucket and watched the creek while you were gone.", "Jeb patched an old bucket.")]

    /// The one beat for a long absence (3.11).
    public static let summaryLines: [LocalLine] = [
        LocalLine("A good long spell passed, and Jeb kept the fields tended and the porch swept.", "Jeb kept the farm tended."),
        LocalLine("While you were gone the garden grew, the creek ran, and Jeb saved you a seat.", "Jeb saved you a seat."),
        LocalLine("Plenty went by while you were gone, and the old farm is still standin'.", "The farm is still standin'.")]

    /// The kinds a plant may take: tokens, `^[a-z][a-z_]{0,23}$`.
    public static let plantKinds = ["weather", "visitor", "gift", "mood"]

    /// The templates for a plant that sprouted: about its entity, by role, or about none.
    public static func sprout(kind: String, role: EntityRole?) -> [LocalLine] {
        switch (kind, role) {
        case ("weather", .figure?): return [LocalLine("The weather turned fickle around {name}, and Jeb took notice.", "Weather turns at {name}."),
                                            LocalLine("A breeze came up and {name} turned a face to it.", "{name} feels the breeze.")]
        case ("weather", .place?): return [LocalLine("The weather turned fickle around {name}, and Jeb took notice.", "Weather turns at {name}."),
                                           LocalLine("A breeze came up and swept on through {name}.", "A breeze at {name}.")]
        case ("weather", .thing?): return [LocalLine("The weather turned fickle around {name}, and Jeb took notice.", "Weather turns at {name}."),
                                           LocalLine("A breeze came up and rattled {name} a little.", "A breeze stirs {name}.")]
        case ("weather", nil): return [LocalLine("A change in the weather rolled over the ridge.", "Weather rolls in."),
                                       LocalLine("Clouds gathered over the hills, then thought better of it.", "Clouds come and go.")]
        case ("visitor", .figure?): return [LocalLine("{name} came calling with news from down the holler.", "{name} brings news."),
                                            LocalLine("{name} stopped by the gate with a story and a grin.", "{name} stops by.")]
        case ("visitor", .place?): return [LocalLine("A stranger stopped at {name} and tipped a hat to Jeb.", "A stranger at {name}."),
                                           LocalLine("Fresh tracks led up to {name} and off again.", "Tracks lead to {name}.")]
        case ("visitor", .thing?): return [LocalLine("Company came up the lane to have a look at {name}.", "Company admires {name}."),
                                           LocalLine("A stranger stopped by the gate to ask Jeb about {name}.", "Folks ask about {name}.")]
        case ("visitor", nil): return [LocalLine("A peddler's cart rattled up the lane and rolled on.", "A cart rattles past."),
                                       LocalLine("A stranger waved from the road and kept walkin'.", "A stranger waves.")]
        case ("gift", .figure?): return [LocalLine("{name} left a basket of apples on Jeb's porch.", "{name} leaves apples."),
                                         LocalLine("{name} set a jar of honey by the door and slipped off.", "{name} leaves honey.")]
        case ("gift", .place?): return [LocalLine("Somebody left a basket of apples for Jeb at {name}.", "Apples left at {name}."),
                                        LocalLine("Jeb found a jar of honey set out at {name}.", "Honey waits at {name}.")]
        case ("gift", .thing?): return [LocalLine("Somebody left a basket of apples beside {name}.", "Apples beside {name}."),
                                        LocalLine("Somebody tied a ribbon on {name} and slipped off.", "A ribbon on {name}.")]
        case ("gift", nil): return [LocalLine("Somebody left a jar of preserves on the porch.", "A jar waits on the porch."),
                                    LocalLine("A basket of eggs sat by the gate, no name on it.", "Eggs sit by the gate.")]
        case ("mood", .figure?): return [LocalLine("{name} was in fine spirits and it caught on all around.", "{name} is in good spirits."),
                                         LocalLine("{name} whistled all day, light as a feather.", "{name} whistles along.")]
        case ("mood", .place?): return [LocalLine("A cheerful sort of mood hung over {name}.", "Good cheer at {name}."),
                                        LocalLine("{name} was so peaceful that Jeb sat a spell.", "Jeb rests at {name}.")]
        case ("mood", .thing?): return [LocalLine("The sight of {name} put the whole farm in fine spirits.", "{name} cheers the farm."),
                                        LocalLine("Jeb whistled while he worked beside {name}.", "Jeb whistles by {name}.")]
        case ("mood", nil): return [LocalLine("A quiet settled over the farm, easy and slow.", "The farm settles down."),
                                    LocalLine("A cheerful sort of mood drifted over the farm.", "A cheerful mood drifts by.")]
        default: return []
        }
    }
}
