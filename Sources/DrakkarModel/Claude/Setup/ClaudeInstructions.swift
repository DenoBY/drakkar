#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The user's own instructions to Claude Code in `~/.claude`, which Drakkar keeps the same on the user's servers.
///
/// Only these go: the sign-in, the sessions, `settings.json` and MCP servers do not (`settings.json` has a transfer
/// of its own, ``ClaudeSettingsTransfer``).
package enum ClaudeInstructions {
    /// The files and folders of `~/.claude` that hold the instructions.
    package static let roots: Set<String> = ["CLAUDE.md", "skills", "agents", "commands", "output-styles"]

    /// Names of files the Mac makes beside the user's own, which no machine needs.
    static let litter: Set<String> = [".DS_Store"]

    /// Whether `path`, relative to `~/.claude` with `/` between its parts, is a file of the instructions.
    ///
    /// A path of nothing but plain names under a root: no `.` or `..`, no empty part, no leading slash, and not
    /// the Mac's litter.
    package static func holds(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, roots.contains(first) else { return false }
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        guard let name = parts.last, !litter.contains(name) else { return false }
        // `CLAUDE.md` is a file; the other roots are folders, whose files are below them.
        return first == "CLAUDE.md" ? parts.count == 1 : parts.count > 1
    }
}

/// A file of the instructions as the Mac has it.
package struct ClaudeInstructionFile: Codable, Hashable, Sendable {
    /// The path relative to `~/.claude`, `/` between its parts (``ClaudeInstructions/holds(_:)``).
    package var path: String
    /// The SHA-256 of its bytes, lowercase hex.
    package var sha256: String
    /// Whether it runs, such as a skill's script.
    package var executable: Bool
    /// Its bytes; `nil` when the machine has them already, by the hash its list gave.
    package var content: Data?

    package init(path: String, sha256: String, executable: Bool, content: Data? = nil) {
        self.path = path
        self.sha256 = sha256
        self.executable = executable
        self.content = content
    }
}
