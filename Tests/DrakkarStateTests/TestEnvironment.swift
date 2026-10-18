import DrakkarServices
import Foundation

/// The environment processes started by the tests inherit.
nonisolated enum TestEnvironment {
    /// The test process's environment without `DRAKKAR_*` and a foreign Claude Code session's variables.
    ///
    /// Run from a Drakkar tab, the tests inherit its hook address, token and agent copies folder: hooks,
    /// shells and claude they start would report to the running app and put copies in the real `~/.drakkar`.
    static let inherited: [String: String] = SessionEnvironment.current.filter { !$0.key.hasPrefix("DRAKKAR_") }
}
