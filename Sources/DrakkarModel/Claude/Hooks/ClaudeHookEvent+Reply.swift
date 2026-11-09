extension ClaudeHookEvent {
    /// The input key that holds the file, per tool whose edits the hook server checks against the agent's scope.
    package static let editedFileKeys = [
        "Edit": "file_path",
        "Write": "file_path",
        "MultiEdit": "file_path",
        "NotebookEdit": "notebook_path",
    ]

    /// What the reply to this hook may hold: context for `SessionStart` and `SubagentStart`, a check for a
    /// `PreToolUse` of a file-editing tool, nothing for the rest.
    package var reply: AgentHookReply {
        switch name {
        case .sessionStart, .subagentStart: .context
        case .preToolUse where toolName.map { Self.editedFileKeys[$0] != nil } == true: .editCheck
        default: .empty
        }
    }
}
