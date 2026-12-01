// Pure decisions for a world.db migration that is running (docs/design/connectors.md, 3.13). Foundation only, so the
// world test compiles it standalone. Nothing here touches the store, the menu or a process.

import Foundation

/// What the status-bar menu does while a migration runs: every item is off except the status line, and that line says why.
struct MigrationGate: Equatable {
    static let statusText = "Upgrading Jeb's data…"

    let migrating: Bool

    /// Whether a menu action may run. The test hook and a menu that was open when the migration began both reach the
    /// actions regardless of `isEnabled`, so each action asks this first.
    var actionsAllowed: Bool { !migrating }

    /// An item's enabled state: what it would be, switched off while migrating.
    func enabled(_ normally: Bool) -> Bool { normally && !migrating }

    /// The first line of the menu.
    func statusLine(_ normally: String) -> String { migrating ? Self.statusText : normally }
}

enum ShutdownStep: Equatable {
    case wait
    case proceed
}

/// Quit, logout and the stop signals wait for a running migration (its transaction rolls back if the process dies, so
/// giving up is safe), but only so long: launchd would kill the process soon after anyway.
enum ShutdownGate {
    static let bound: TimeInterval = 10

    static func decide(migrating: Bool, elapsed: TimeInterval, bound: TimeInterval = ShutdownGate.bound) -> ShutdownStep {
        migrating && elapsed < bound ? .wait : .proceed
    }
}
