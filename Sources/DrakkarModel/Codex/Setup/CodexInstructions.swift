/// The user's own instructions to Codex, which Drakkar keeps the same on the user's servers: those of `~/.codex`, and
/// the skills of `~/.agents`, which Codex reads from the home whatever its `CODEX_HOME` is.
///
/// Only these go: the sign-in, the sessions and `config.toml` with its MCP servers and their keys do not.
package enum CodexInstructions {
    static let files: Set<String> = ["AGENTS.md", "AGENTS.override.md"]
    /// Codex reads it still, for those who have skills there.
    static let skills = "skills"
    package static let roots = files.union([skills])
    private static let homeSkills = ".agents/skills"
    package static let homeRoots: Set<String> = [homeSkills]

    /// Whether `path`, relative to `~/.codex`, or to the home for a skill of `~/.agents`, with `/` between its parts, is
    /// a file of the instructions, a path of nothing but plain names.
    ///
    /// Codex lays its own skills in `skills/.system` on every machine, and no hidden file of
    /// the Mac goes either.
    package static func holds(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let isInHome = liesInHome(path)
        guard let first = parts.first,
            parts.dropFirst(isInHome ? 1 : 0).allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") })
        else { return false }
        if isInHome { return true }
        return parts.count == 1 ? files.contains(String(first)) : first == skills
    }

    package static func liesInHome(_ path: String) -> Bool { PathKey.isStrictlyInside(path, homeSkills) }
}
