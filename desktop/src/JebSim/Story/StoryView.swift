import Foundation

/// What the scenes draw now: one place, the cast's story line, and a few flags.
public struct StoryView {
    public var kind = StoryKind.home
    public var token: String?          // the camp's session
    public var phase = StoryPhase.stay
    public var line: String?           // the story line up now (leaving, road, arrival beat)
    public var goodbye = false         // the leaving beat is a goodbye to an ended session
    public var acting: String?         // at home: the session whose record he acts out (the lead)
    public var trip: Trip?
    public var cast: StageCast?        // what the story beat up now draws: people, things, a crowd and a place (road, arrival, camp or home)
    public var queue = 0               // calls waiting
    public init() {}
    public var key: String {
        switch kind {
        case .home: return "home"
        case .camp: return "camp:\(token ?? "")"
        case .road: return "road:\(trip?.id ?? 0)"
        }
    }
    public var signature: String { "\(key)|\(phase)|\(line ?? "")|\(goodbye)|\(acting ?? "")" + (cast.map { "|cast:\($0.beat)" } ?? "") }
    public var kindName: String { kind == .home ? "home" : kind == .camp ? "camp" : "road" }
}
