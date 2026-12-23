#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `claude` command line of a question about the code of a copy: a run without a terminal that only reads.
///
/// Every question names the whole set, a resumed one too: a resumed session restores none of it. The instructions go
/// with `--append-system-prompt` and the snapshot of the system prompt off, so a session the user resumes in a
/// terminal goes on without them. The question goes through stdin, as an automation's prompt.
package enum ClaudeAskCommand {
    /// The tools that exist in a question.
    package static let tools = ["Read", "Grep", "Glob", "Bash"]
    /// The commands allowed without asking; `<command> *` allows the bare command too.
    package static let allowedCommands = ["git blame", "git log", "git show"]

    /// Returns what the agent is told besides its own instructions.
    ///
    /// - Parameter sessions: The folder of the transcripts of the copy's past sessions, at its real path; `nil` before
    ///   any session ran there.
    /// - Returns: The lines, joined by line breaks.
    package static func instructions(sessions: String?) -> String {
        var lines = [
            "You answer questions about the code in this working copy.",
            "Reply in the language of the question.",
            "Start with the direct answer, in 1–5 sentences of plain words. No headings, no retelling of the code, "
                + "no list of what you checked.",
            "Stay on what was asked and on the code sent with it. Do not add a review, other problems or advice nobody "
                + "asked for.",
            "Give details, steps or a longer explanation only when the user asks for them.",
            "If the question can be read in two ways, answer the likelier one and say in one line how you read it.",
            "You cannot edit files: show a change as a short snippet, only when it helps.",
            "Give file paths from the copy root.",
        ]
        if let sessions {
            lines.append(
                "Past sessions of agents in this copy are in \(sessions) as JSONL transcripts, one file per session: "
                    + "search them only when asked why the code is the way it is."
            )
        }
        return lines.joined(separator: "\n")
    }

    /// Returns the arguments of a question.
    ///
    /// - Parameters:
    ///   - session: The session the question goes to.
    ///   - sessions: The folder of the transcripts of the copy's past sessions, at its real path; `nil` before any
    ///     session ran there.
    ///   - settingsFile: The run's settings (``settings(copy:sessions:env:)``) in a file of its own.
    /// - Returns: The arguments.
    /// - Throws: ``AgentHeadlessRefusal`` with `.unusableValue` for a session's id that is no UUID, `.unusableFolder`
    ///   for a path that is not absolute.
    package static func arguments(session: AskSession, sessions: String?, settingsFile: String)
        throws(AgentHeadlessRefusal) -> [String]
    {
        guard UUID(uuidString: session.id) != nil else {
            throw AgentHeadlessRefusal(cause: .unusableValue, description: "This conversation's session can't be used.")
        }
        for path in [sessions, settingsFile].compactMap(\.self) where !path.hasPrefix("/") {
            throw AgentHeadlessRefusal(cause: .unusableFolder, description: "This path is not absolute: \(path)")
        }
        var arguments = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages"]
        arguments += ["--setting-sources", "", "--strict-mcp-config", "--tools", tools.joined(separator: ",")]
        for command in allowedCommands {
            arguments += [ClaudeCommandLine.allowedToolsOption, "\(ClaudeHeadlessCommand.shellTool)(\(command) *)"]
        }
        // `--add-dir` takes several values: an option must follow it.
        if let sessions { arguments += [ClaudeCommandLine.addDirOption, sessions] }
        arguments += [ClaudeCommandLine.permissionModeOption, "dontAsk", "--permission-prompts", "none"]
        arguments += [ClaudeCommandLine.settingsOption, settingsFile]
        arguments += ["--system-prompt-snapshot", "off", "--append-system-prompt", instructions(sessions: sessions)]
        switch session {
        case .new(let id): arguments += ["--session-id", id]
        case .resume(let id): arguments += ["--resume", id]
        }
        return arguments
    }

    /// Returns the settings of a question as JSON text.
    ///
    /// Reading and writing outside its folders is blocked, and its commands run in `claude`'s sandbox, which lets them
    /// write nowhere in the copy and the transcripts of its sessions.
    ///
    /// Permission rules hold `claude`'s own file tools, not what a command writes: `git log --output=<path>` under
    /// the rule of `git log` would write anywhere.
    ///
    /// - Parameters:
    ///   - copy: The copy, at its real path.
    ///   - sessions: The folder of the transcripts of the copy's past sessions, at its real path; `nil` for none.
    ///   - env: The variables the settings put over the run's environment: the proxy Drakkar sets, its password in,
    ///     so the text goes into a file, never on the command line; empty for none.
    /// - Returns: The text for `--settings`.
    /// - Throws: ``AgentHeadlessRefusal`` with `.unusableFolder` when a folder can't be named to the sandbox exactly.
    package static func settings(copy: String, sessions: String?, env: [String: String] = [:])
        throws(AgentHeadlessRefusal) -> String
    {
        for path in [copy, sessions].compactMap(\.self)
        where path.unicodeScalars.contains(where: ClaudeHeadlessSettings.unusableCharacters.contains) {
            throw AgentHeadlessRefusal(
                cause: .unusableFolder,
                description: "Claude Code can't be kept from writing in this folder: its path has one of "
                    + "* ? [ ] { } \" \\ or a control character: \(path)"
            )
        }
        var settings = ClaudeHeadlessSettings.Settings()
        if !env.isEmpty { settings.env = env }
        settings.sandbox = ClaudeHeadlessSettings.Sandbox(
            filesystem: .init(denyWrite: [copy, sessions].compactMap(\.self), allowWrite: []),
            network: nil
        )
        return try ClaudeHeadlessSettings.encoded(settings)
    }
}
