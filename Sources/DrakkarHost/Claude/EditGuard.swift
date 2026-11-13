import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Refuses Claude Code's `PreToolUse` of a file-editing tool whose file lies outside the agent's
/// ``AgentEditScope`` (``EditScopeCheck``).
///
/// Only the tools that name the file they write are checked: `Edit`, `Write`, `MultiEdit`
/// (`tool_input.file_path`) and `NotebookEdit` (`tool_input.notebook_path`); Bash is not parsed.
/// The folders Claude Code writes in its normal work (plans, memory, todos) and the temporary folders
/// stay writable: they hold none of the project's files. The rest of Claude Code's folder does not:
/// its settings and `CLAUDE.md` steer every agent, the main checkout's included.
///
/// An edit Drakkar does not answer within the hook's timeout, or one made through Bash, goes unchecked.
///
/// The output shape, checked against https://code.claude.com/docs/en/hooks (Claude Code 2.1.301):
/// `hookSpecificOutput.permissionDecision: "deny"` with `permissionDecisionReason`, which claude reads.
enum EditGuard {
    /// Returns the folders of `claude` Claude Code writes in its normal work, and the temporary folders.
    ///
    /// `plans` holds the plan of plan mode, `projects` the memory of each project, `todos` the todo lists.
    static func writable(in claude: ClaudeFolders) -> [URL] {
        ["plans", "projects", "todos"].map { claude.root.appending(path: $0, directoryHint: .isDirectory) }
            + EditScopeCheck.temporaryFolders
    }

    /// The file `hook` edits, `nil` for a hook that is no `PreToolUse` of a file-editing tool or names no file.
    ///
    /// A relative path is taken from the hook's `cwd` (``EditScopeCheck/refusal(ofEditing:cwd:scope:writable:)``).
    static func editedFile(of hook: ClaudeHookEvent) -> EditedFile? {
        guard hook.reply == .editCheck, let path = hook.toolInput?.filePath, !path.isEmpty else { return nil }
        return EditedFile(path: path, cwd: hook.cwd.map { $0.path(percentEncoded: false) })
    }

    /// The hook's JSON output refusing the edit for `reason`.
    static func deny(_ reason: String) -> [UInt8] {
        let output = Output(
            hookSpecificOutput: Output.Specific(
                hookEventName: "PreToolUse",
                permissionDecision: "deny",
                permissionDecisionReason: reason
            )
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Only strings: encoding cannot fail.
        return (try? encoder.encode(output)).map { [UInt8]($0) } ?? []
    }

    private struct Output: Encodable {
        struct Specific: Encodable {
            let hookEventName: String
            let permissionDecision: String
            let permissionDecisionReason: String
        }

        let hookSpecificOutput: Specific
    }
}
