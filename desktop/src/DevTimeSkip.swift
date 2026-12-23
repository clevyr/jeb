// DevTimeSkip.swift: the dev time skip's saved skew (docs/design/story-engine.md chunk 3.14). The Dev menu (StatusMenu.swift) moves the
// sim clock forward (SimClock.skip) and saves the total here, so a restart keeps the sim where it was: rows already written to the dev
// world.db carry those later times. The skew only grows; New world sets it back to 0 (and restarts).
// The whole file is wrapped in #if JEB_DEV_BUILD, which only dev/run sets, so a release binary carries none of it
// (dev/release/devscan.sh checks that). Tested by desktop/tests/run-devskip-test.sh (D6).
#if JEB_DEV_BUILD
import Foundation

enum DevSkew {
    static func path(home: String) -> String { home + "/dev/time-skew" }

    /// The saved skew in seconds; 0 when there is none or the file holds anything but a finite number of seconds that is 0 or more.
    static func load(home: String) -> TimeInterval {
        guard let text = try? String(contentsOfFile: path(home: home), encoding: .utf8),
              let s = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), s.isFinite, s >= 0 else { return 0 }
        return s
    }

    /// Saves `seconds` when it is not less than the saved skew. False when refused or not written.
    @discardableResult
    static func save(home: String, _ seconds: TimeInterval) -> Bool {
        guard seconds.isFinite, seconds >= load(home: home) else { return false }
        return write(home: home, seconds)
    }

    /// Back to no skew (New world).
    @discardableResult
    static func reset(home: String) -> Bool { write(home: home, 0) }

    private static func write(home: String, _ seconds: TimeInterval) -> Bool {
        let fm = FileManager.default
        let dir = home + "/dev"
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
            let tmp = dir + "/.time-skew.tmp"
            fm.createFile(atPath: tmp, contents: Data(String(format: "%.0f\n", seconds).utf8), attributes: [.posixPermissions: 0o600])
            _ = try fm.replaceItemAt(URL(fileURLWithPath: path(home: home)), withItemAt: URL(fileURLWithPath: tmp))
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path(home: home))
            return true
        } catch { return false }
    }
}
#endif
