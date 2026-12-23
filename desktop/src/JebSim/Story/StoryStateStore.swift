// The thread state a restart keeps: the day, the thread's id and its step, as the bytes {"d":"…","id":"…","step":N}\n.
// The store only moves bytes; the sim encodes and validates them, so every store holds the same rules.

import Foundation

public protocol StoryStateStore: AnyObject {
    /// The saved bytes, or nil when there are none.
    func load() -> Data?
    func save(_ data: Data)
}

/// Keeps nothing (a bench or script run that must write no file).
public final class NullStoryStateStore: StoryStateStore {
    public init() {}
    public func load() -> Data? { nil }
    public func save(_ data: Data) {}
}

/// Keeps the bytes in memory (tests).
public final class InMemoryStoryStateStore: StoryStateStore {
    public var data: Data?
    public init(data: Data? = nil) { self.data = data }
    public func load() -> Data? { data }
    public func save(_ data: Data) { self.data = data }
}

public enum StoryState {
    public static func encode(day: String, id: String, step: Int) -> Data {
        Data("{\"d\":\"\(day)\",\"id\":\"\(id)\",\"step\":\(step)}\n".utf8)
    }

    /// The state in `data`, if it is small and every field checks (a real day key, a known thread, a step in range).
    public static func decode(_ data: Data) -> (day: String, id: String, step: Int)? {
        guard data.count < 1024,
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let day = d["d"] as? String, isDateKey(day), let id = d["id"] as? String, THREADS.contains(where: { $0.id == id }),
              let step = (d["step"] as? NSNumber)?.intValue, (0...CLOSED_STEP).contains(step) else { return nil }
        return (day, id, step)
    }
}
