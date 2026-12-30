#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CodexHookEvent {
    /// What the agent asks the user with this event's tool; `nil` for an event without a tool.
    ///
    /// Codex tells it before it decides whether to ask: a `PermissionRequest` comes for a call it then allows itself.
    package var ask: AgentAsk.Draft? {
        guard let toolName, !toolName.isEmpty else { return nil }
        if let shownCommand { return AgentAsk.Draft(verb: .run, subject: .command(shownCommand)) }
        if let file = patchedFiles.first {
            let subject: AgentAsk.Subject =
                patchedFiles.count == 1 ? .path(file) : .text(plural(patchedFiles.count, "file"))
            return AgentAsk.Draft(verb: .edit, subject: subject)
        }
        if let question = questions.first {
            return AgentAsk.Draft(verb: .answer, subject: .text(question), moreQuestions: questions.count - 1)
        }
        return AgentAsk.Draft(verb: .use, subject: .text(CodexTools.shownTitle(toolName)))
    }

    /// What the tool runs, on one line; `nil` for an event without a tool.
    var activity: String? {
        guard let toolName, !toolName.isEmpty else { return nil }
        if let told = shownCommand.flatMap({ ToolActivity.command($0, in: cwd) }) { return told }
        if let file = patchedFiles.first {
            let count = patchedFiles.count
            return count == 1 ? ToolActivity.file("Edit", file) : "Edit \(plural(count, "file"))"
        }
        return CodexTools.shownTitle(toolName)
    }

    /// The shell command, `nil` when it has nothing to show.
    private var shownCommand: String? {
        command.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    }
}
