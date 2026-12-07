// Where the Slack scope file lives and how it is read and written (see Scope.swift for what is in it). Uses `writePrivate` (World.swift).

import Foundation

func scopePath(home: String) -> String { home + "/scope.json" }

/// The scope in home/scope.json: nil when the file is missing or is not a scope file.
func readScope(home: String) -> SlackScope? {
    guard let data = FileManager.default.contents(atPath: scopePath(home: home)) else { return nil }
    return SlackScope.decode(data)
}

/// Writes the scope to home/scope.json, atomically and at 0600. Returns whether the file is in place.
@discardableResult
func writeScope(_ scope: SlackScope, home: String) -> Bool {
    writePrivate(path: scopePath(home: home), data: scope.encode())
}
