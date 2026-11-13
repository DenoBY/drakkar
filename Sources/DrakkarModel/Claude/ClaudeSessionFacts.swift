#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Drakkar knows of Claude Code's sessions without reading them, the same for the host that reads them
/// and the client that shows them.
package enum ClaudeSessionFacts {
    /// A note under the rename field on where else the new title shows.
    package static let renameNote = "Claude Code shows it too (/rename)"

    /// Folders inside a project where Claude Code makes copies of it by itself: `--worktree` sessions and
    /// isolated subagents run in them.
    package static func copyFolders(inProject root: URL) -> [URL] {
        [root.appending(path: ".claude/worktrees", directoryHint: .isDirectory)]
    }
}
