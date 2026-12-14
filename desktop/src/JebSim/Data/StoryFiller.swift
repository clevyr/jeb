// The story's words as data: the threads (one a day, a step a trip), the codas, the reasons, the goodbyes, the waysides and
// the made-up place names. Every line is built from this fixed vocabulary; no model call and no network.

import Foundation

public struct Slots {
    public let place, from, carry, tod, season, weather, dog, reason: String
    public init(place: String, from: String, carry: String, tod: String, season: String, weather: String, dog: String, reason: String) {
        self.place = place; self.from = from; self.carry = carry; self.tod = tod; self.season = season; self.weather = weather; self.dog = dog; self.reason = reason
    }
}

public func pick(_ list: [String], _ seed: UInt32) -> String { list[Int(seed % UInt32(list.count))] }

/// Fills the {slots} of a line.
public func expand(_ template: String, _ s: Slots) -> String {
    var out = template
    for (k, v) in [("{reason}", s.reason), ("{place}", s.place), ("{from}", s.from), ("{carry}", s.carry), ("{tod}", s.tod),
                   ("{season}", s.season), ("{weather}", s.weather), ("{dog}", s.dog)] {
        out = out.replacingOccurrences(of: k, with: v)
    }
    return out
}

public struct StepDef { public let leave: String, road: String, arrive: String }
public struct ThreadDef { public let id: String, carry: String, open: StepDef, mid: [StepDef], close: StepDef }

/// After the thread has closed for the day: plain wanderings.
public let CLOSED_STEP = 90

private func S(_ l: String, _ r: String, _ a: String) -> StepDef { StepDef(leave: l, road: r, arrive: a) }

public let REASONS: [Reason: [String]] = [
    .newArea: ["Somethin' new yonder", "Never seen that holler", "A new trail's opened up"],
    .areaAgain: ["Been a spell since last", "Time I checked back in", "Ain't seen it in ages"],
    .event: ["Somethin's afoot yonder", "Heard a ruckus up there", "Reckon I best look in"],
    .hands: ["Hired hands are at it", "Help's arrived yonder", "Hands are workin' there"],
    .longWork: ["Been at it a long while", "Hard worker, that one", "Not a break in sight"],
    .ship: ["Truck's headed out", "A load's off to market", "Shippin' day yonder"],
    .weather: ["Skies are a-turnin'", "Rain's a-comin' yonder", "Weather's on the move"],
    .errand: ["Got an errand to run", "Errand's a-callin' me", "Need to run an errand"],
    .ended: ["That one's all done"],
    .night: ["Night's a-settlin' in", "Dark's comin' down", "The whippoorwills are up"],
    .homeward: ["Supper's a-waitin'", "My porch is callin'", "Time I headed home", "Home's callin' me"],
]

public let GOODBYES = ["So long, {from}. Fine company.", "{from} has packed it in. Fare thee well.", "Wave goodbye, {dog}. That's {from} done.",
                "Fire's out at {from}. So long, friend."]

public let WAYSIDES: [Wayside] = [
    Wayside(act: "deer", day: true, night: false, lines: ["A deer's watchin' me. I'm watchin' it.", "That doe don't scare easy."]),
    Wayside(act: "turkey", day: true, night: false, lines: ["Them turkeys own this road.", "Turkey crossin'. I'll wait."]),
    Wayside(act: "hen", day: true, night: false, lines: ["That hen's far from her coop.", "A loose hen. Not mine, I swear."]),
    Wayside(act: "groundhog", day: true, night: true, lines: ["Whistle pig says it's {season}.", "Whistle pig's out sunnin' himself."]),
    Wayside(act: "cardinal", day: true, night: false, lines: ["A cardinal's singin'. Good luck, that.", "Red bird on the fence. Fair omen."]),
    Wayside(act: "owl", day: false, night: true, lines: ["Hoot owl asks who walks so late.", "That owl knows my business."]),
    Wayside(act: "opal", day: true, night: false, lines: ["Miss Opal's wavin' from her gate.", "Miss Opal says tell {place} hello."]),
    Wayside(act: "cow", day: true, night: false, lines: ["A cow in the road. Moo to you too.", "Whose cow is that, I wonder."]),
    Wayside(act: "bear", day: true, night: true, lines: ["Bear! Easy now. He's gone.", "A black bear. We'll step around."]),
]

public let CODA = [
    S("{reason}. Just stretchin' my legs.", "Nothin' like a walk in the {season}.", "Here I am. Nothin' much to report."),
    S("{reason}. Time to see what's what.", "{weather} {tod}, and the road's mine.", "All quiet here. Mostly."),
    S("{reason}. {dog}'s itchin' to roam.", "Whistle a tune and the miles pass.", "A fine spot. We'll bide a while."),
    S("{reason}. Another mile or two.", "The ridge looks right pretty now.", "Home away from home, this."),
]

public let THREADS: [ThreadDef] = [
    ThreadDef(id: "plow", carry: "a plow point",
        open: S("{reason}. Got {carry} to see to.", "Vern's {carry} ain't gettin' lighter.", "Reckon this is the stop for {carry}."),
        mid: [S("{reason}. {dog}, fetch {carry}.", "Vern swore it'd cut like butter.", "Not the right one. On we go, {dog}."),
              S("{reason}. Still haulin' {carry}.", "A plow point's heavy company.", "Somebody here sharpened one like it."),
              S("{reason}. {place} may have one.", "Hard {season} dirt breaks a good point.", "Right plow, wrong field. Hmm.")],
        close: S("{reason}. Vern gets {carry} back.", "Home by dark, plow point in hand.", "Vern's got his point. Supper's mine.")),
    ThreadDef(id: "pie", carry: "Miss Opal's pie",
        open: S("{reason}. Opal sent along a pie.", "Don't you dare peek, {dog}.", "Special delivery, fresh from the oven."),
        mid: [S("{reason}. The pie's still warm.", "Smells like cinnamon the whole way.", "That's the wrong table. Hmm."),
              S("{reason}. {carry} must travel.", "{dog} keeps eyein' that pie.", "Left a slice. Fair is fair."),
              S("{reason}. Last of the pie.", "One bite wouldn't hurt. Would it?", "Only crumbs left. Don't tell Opal.")],
        close: S("{reason}. Tell Opal it kept.", "Home with a clean plate and a story.", "Opal's pie made it. So did I.")),
    ThreadDef(id: "fiddle", carry: "the old fiddle",
        open: S("{reason}. {carry} needs new strings.", "{tod} is good for tunin'.", "A string for the fiddle, if you please."),
        mid: [S("{reason}. Strings are comin'.", "Hummin' scales to keep time.", "That string's too thick. Next."),
              S("{reason}. Rehearsin' for Saturday.", "Little Liza Jane, one more time.", "Played a reel. Folks clapped some."),
              S("{reason}. Nearly in tune.", "{dog} howls on the high notes.", "The fiddle sings. Mostly.")],
        close: S("{reason}. Social's all set.", "A reel for the whole holler tomorrow.", "{carry} is tuned. Time to rest.")),
    ThreadDef(id: "mule", carry: "a lead rope",
        open: S("{reason}. Hannah's slipped her rope.", "Mule tracks, headin' that way.", "Seen a mule? Answers to Hannah."),
        mid: [S("{reason}. Follow them hoofprints.", "{dog} has the scent, I'd bet.", "No mule. Just a good view."),
              S("{reason}. Hannah's a stubborn one.", "A mule goes where a mule pleases.", "She was here? Figures."),
              S("{reason}. Hot on her trail.", "Fresh droppings. Gettin' close.", "There she is, chewin' the clover.")],
        close: S("{reason}. Leadin' Hannah home.", "Hannah walks and I don't say a word.", "Hannah's in her stall. Bless her.")),
    ThreadDef(id: "revenuer", carry: "a jar of cider",
        open: S("{reason}. Hear a revenuer's about.", "Walkin' casual. Nothin' to see, {dog}.", "Just cider here. Honest cider."),
        mid: [S("{reason}. Hidin' the good stuff.", "I whistle so I look innocent.", "Tarp's over the still. Move along."),
              S("{reason}. Checkin' for strangers.", "Is that a hat behind the pine?", "Nobody here but us, thank goodness."),
              S("{reason}. Watchin' the watcher.", "He ain't half as sneaky as he thinks.", "He's gone. Pour a cup for luck.")],
        close: S("{reason}. All clear, I reckon.", "Home free, {carry} and all.", "No revenuer. Moonshine's a rumor.")),
    ThreadDef(id: "frost", carry: "a wool blanket",
        open: S("{reason}. Frost's a-comin'.", "Feel that bite {tod}?", "Cover the crops. Frost won't wait."),
        mid: [S("{reason}. More blankets needed.", "{weather} out, and gettin' colder.", "Tucked 'em in. Sleep tight, corn."),
              S("{reason}. Checkin' the apples.", "My breath's a-smokin' now.", "Apples are fine. Tough little fellers."),
              S("{reason}. Wood for the stove.", "Cold comin' down off the ridge.", "Stacked some kindlin'. Warm hands.")],
        close: S("{reason}. Blanket for the porch.", "Frost on the fence by mornin', mark me.", "All tucked in. Good night, {season}.")),
    ThreadDef(id: "bees", carry: "news for the bees",
        open: S("{reason}. Bees need {carry}.", "Ya always tell the bees first.", "Bees, I've got news. Settle down."),
        mid: [S("{reason}. Bees gettin' restless.", "Hush now, they hear everything.", "Told 'em. They hummed. Good sign."),
              S("{reason}. Honey owed to Opal.", "{season} honey's the sweetest.", "A comb for Opal. Don't tell the bees."),
              S("{reason}. Checkin' the hives.", "Buzz of the bees, a fine tune.", "Hives are humming. All's well.")],
        close: S("{reason}. Last word for the bees.", "Dusk, and the hives gone quiet.", "Bees are told. Sweet dreams to all.")),
    ThreadDef(id: "sorghum", carry: "a sorghum skimmer",
        open: S("{reason}. Sorghum's boilin' down.", "The whole holler smells sweet.", "Who's got a skimmer? Mine's lost."),
        mid: [S("{reason}. Fetch more cane juice.", "A good boil takes patience.", "Cane's in the pot. Stir, stir, stir."),
              S("{reason}. Foam wants skimmin'.", "Stir slow and don't scorch it.", "Skimmed it clean. Honest work."),
              S("{reason}. Almost thick enough.", "Test it on a spoon, as Granny said.", "Thick as molasses. That's the stuff.")],
        close: S("{reason}. Jars for the shelf.", "Home with warm jars and sticky hands.", "Sorghum's put up. That'll do.")),
    ThreadDef(id: "letter", carry: "a letter",
        open: S("{reason}. Got {carry} for someone.", "No name on it, just a smudge.", "Anyone expectin' a letter?"),
        mid: [S("{reason}. Somebody's expectin' it.", "I won't peek. Much.", "Not for you? Pity."),
              S("{reason}. Askin' around some more.", "A letter's a burden of hope.", "They pointed me elsewhere. Odd."),
              S("{reason}. Maybe the postmaster knows.", "The smudge looks like a fox, kinda.", "A fox on the seal! That's Granny's.")],
        close: S("{reason}. Letter's goin' home.", "It was for me all along. Imagine.", "Granny wrote it. I'll read by lamplight.")),
    ThreadDef(id: "fence", carry: "a coil of wire",
        open: S("{reason}. Fence needs mendin'.", "Deer love a gap in the wire.", "Spare wire? The fence won't mend itself."),
        mid: [S("{reason}. Fetchin' more staples.", "{dog} checks every post.", "Got a handful. They'll hold."),
              S("{reason}. Posts gone soft.", "Rot gets in come {season}.", "New posts, sound as an oak."),
              S("{reason}. Last stretch of wire.", "Hammer and a prayer, that's all.", "Fence is tight. Let the deer try.")],
        close: S("{reason}. Fence is finished.", "I'll count the posts. One, two, three.", "Fence stands. Even the deer approve.")),
    ThreadDef(id: "ramps", carry: "a sack for ramps",
        open: S("{reason}. Ramps are up, I hear.", "Wild leeks in the shade, {tod}.", "Anyone know a ramp patch?"),
        mid: [S("{reason}. Follow the oniony smell.", "Dig 'em gentle, leave some be.", "Found a patch. Wild as can be."),
              S("{reason}. Fry 'em with taters.", "{dog} sneezes at the stink.", "Cleaned a mess of 'em. Lord, the smell."),
              S("{reason}. Share with the neighbors.", "Smellin' like a ramp, and proud.", "Everybody's hungry for ramps.")],
        close: S("{reason}. Ramps for supper.", "Home to a skillet and a good tale.", "Ramps and taters. Supper's blessed.")),
    ThreadDef(id: "light", carry: "a lantern",
        open: S("{reason}. Somethin's up in the sky.", "A light over the ridge, {tod}.", "Anybody else see that light yonder?"),
        mid: [S("{reason}. Chasin' that glow.", "Hush, {dog}. We ain't scared.", "They saw it too. Moth-winged, they say."),
              S("{reason}. Moth-man talk's spreadin'.", "Red eyes in the pines. Or fireflies.", "Fireflies, I'd wager. Mostly."),
              S("{reason}. One more look.", "Wings on the wind, or a hoot owl.", "Nothin' but moonlight. Pity.")],
        close: S("{reason}. Lantern's done its job.", "The glow's gone. Home's a lamp away.", "Mystery's mine to keep. Good night.")),
    ThreadDef(id: "butter", carry: "Granny's recipe",
        open: S("{reason}. Apple butter day's here.", "Cider and cinnamon, that's the way.", "Granny's recipe says stir all day."),
        mid: [S("{reason}. More apples, if you please.", "{weather} out, perfect for stirrin'.", "Peeled a bushel. My hands are pruney."),
              S("{reason}. Kettle wants cinnamon.", "A pinch for luck, a pinch for taste.", "Cinnamon's in. Now we wait."),
              S("{reason}. Jars need scaldin'.", "Pop and hiss, the jars are ready.", "Scalded. Not one cracked.")],
        close: S("{reason}. Butter's put up.", "Home with sticky fingers and cinnamon.", "Apple butter's done. Granny'd approve.")),
    ThreadDef(id: "leaf", carry: "a bundle of leaf",
        open: S("{reason}. Leaf needs hangin'.", "Sweet smell of curin' leaf, {tod}.", "The barn's ready. Hang it high."),
        mid: [S("{reason}. Another bundle to hang.", "{season} sun's good for the crop.", "Hung 'em up. Look at that color."),
              S("{reason}. Barn needs a fire.", "Low and slow, that's the way.", "Smoke's seepin' nice. Don't rush it."),
              S("{reason}. Test the leaf.", "Feel it between two fingers, soft.", "Leaf is cured. Gold as a coin.")],
        close: S("{reason}. Barn's shut for the night.", "Home to a pipe and a porch step.", "Crop's in. Time to rest the hands.")),
    ThreadDef(id: "quilt", carry: "a quilt square",
        open: S("{reason}. Square for the quilt bee.", "Needle and thread, stitch by stitch.", "Brought a square. Where does it go?"),
        mid: [S("{reason}. Run short on blue cloth.", "Scraps make the finest quilts.", "Blue scraps! Bless this quilt."),
              S("{reason}. Stitches need countin'.", "Granny counts in her sleep.", "Fourteen stitches to the inch."),
              S("{reason}. Almost to the border.", "{dog} naps on the finished part.", "Border's on. Look at her shine.")],
        close: S("{reason}. Quilt for the cold nights.", "Wrapped warm, home by lantern light.", "Quilt's done. First one under it's me.")),
]

// MARK: Place names

private let NAME_FIRST = ["Sawmill", "Possum", "Laurel", "Hickory", "Buzzard", "Tarkiln", "Ramp", "Dogwood", "Sourwood", "Wolf", "Pawpaw", "Pine",
                          "Elk", "Mulberry", "Ginseng", "Crawdad", "Corncrib", "Cold", "Raccoon", "Gander", "Tinker", "Shady", "Hog", "Sulphur"]
private let NAME_LAST = ["Holler", "Ridge", "Branch", "Knob", "Gap", "Run", "Fork", "Bottom", "Spring", "Hollow", "Bend", "Camp"]

/// A stable made-up name for a session's camp, from its token alone.
public func placeName(_ token: String) -> String {
    let h = hashOf("place:" + token)
    return "\(NAME_FIRST[Int(h % UInt32(NAME_FIRST.count))]) \(NAME_LAST[Int((h / 31) % UInt32(NAME_LAST.count))])"
}
