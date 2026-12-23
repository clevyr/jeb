// The story's thread state as a file (story.json): the sim hands over the bytes {"d":"…","id":"…","step":N}\n, this writes
// them with mode 0600 through a .tmp file and one rename, so a reader never sees half a file. It makes the folder, and sets
// it to 0700 only when it is the Jeb home folder. No app globals: the path and the home folder come in.

import Foundation
import JebSim

final class StoryStateFile: StoryStateStore {
    private let path: String
    private let homeDir: String?

    init(path: String, homeDir: String?) {
        self.path = path
        self.homeDir = homeDir
    }

    func load() -> Data? { FileManager.default.contents(atPath: path) }

    func save(_ data: Data) {
        let tmp = path + ".tmp"
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let homeDir, dir == homeDir { chmod(dir, 0o700) } // the desktop's own state folder only
        guard FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        rename(tmp, path) // one rename: a reader never sees half a file
    }
}
