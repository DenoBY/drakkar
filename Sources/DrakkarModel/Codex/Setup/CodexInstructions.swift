/// The user's own instructions to Codex in `~/.codex`, which Drakkar keeps the same on the user's servers.
///
/// Only these go: the sign-in, the sessions and `config.toml` with its MCP servers and their keys do not.
package enum CodexInstructions {
    static let files: Set<String> = ["AGENTS.md", "AGENTS.override.md"]
    static let skills = "skills"
    package static let roots = files.union([skills])

    /// Whether `path`, relative to `~/.codex` with `/` between its parts, is a file of the instructions, a path of
    /// nothing but plain names.
    ///
    /// Codex lays its own skills in `skills/.system` on every machine, and no hidden file of
    /// the Mac goes either.
    package static func holds(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = parts.first, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { return false }
        return parts.count == 1 ? files.contains(String(first)) : first == skills
    }
}
