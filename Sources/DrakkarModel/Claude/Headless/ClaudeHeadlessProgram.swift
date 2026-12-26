extension AgentHeadlessProgram {
    /// Its first version is the one with the settings that block reading and writing outside the folders of a run, and
    /// with every sandbox setting of a run with commands.
    package static let claude = AgentHeadlessProgram(
        name: "claude",
        productName: "Claude Code",
        minimumVersion: "2.1.314",
        version: ClaudeHeadlessProgram.version(in:)
    )
}

package enum ClaudeHeadlessProgram {
    /// Returns the version `claude --version` printed, such as `2.1.303` of `2.1.303 (Claude Code)`; `nil` when
    /// the first word is not numbers between dots.
    package static func version(in output: String) -> String? {
        guard let word = output.split(whereSeparator: \.isWhitespace).first,
            word.wholeMatch(of: /\d+(\.\d+)+/.asciiOnlyDigits()) != nil
        else { return nil }
        return String(word)
    }
}
