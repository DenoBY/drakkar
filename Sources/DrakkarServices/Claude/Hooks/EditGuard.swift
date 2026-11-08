import DrakkarModel
import Foundation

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
    /// The input key that holds the file, per checked tool.
    private static let pathKeys = [
        "Edit": "file_path",
        "Write": "file_path",
        "MultiEdit": "file_path",
        "NotebookEdit": "notebook_path",
    ]

    /// Claude Code's work folders and the temporary folders, writable from any workspace.
    static let alwaysWritable = writable(in: ClaudeHome())

    /// Returns the folders of `home` Claude Code writes in its normal work, and the temporary folders.
    ///
    /// `plans` holds the plan of plan mode, `projects` the memory of each project, `todos` the todo lists.
    static func writable(in home: ClaudeHome) -> [URL] {
        ["plans", "projects", "todos"].map { home.root.appending(path: $0, directoryHint: .isDirectory) }
            + EditScopeCheck.temporaryFolders
    }

    /// True for a `PreToolUse` of a tool the guard checks.
    static func checks(_ event: ClaudeHookEvent) -> Bool {
        guard event.name == .preToolUse, let tool = event.toolName else { return false }
        return pathKeys[tool] != nil
    }

    /// Returns the hook's JSON output refusing the edit in `body`, `nil` when the edit may go ahead.
    ///
    /// A relative path is taken from the hook's `cwd` (``EditScopeCheck/refusal(ofEditing:cwd:scope:writable:)``).
    ///
    /// - Parameters:
    ///   - body: The `PreToolUse` input as Claude Code sent it.
    ///   - scope: Where the agent may edit.
    ///   - writable: Folders writable on top of the scope; ``alwaysWritable`` by default.
    /// - Returns: The reply body, or `nil` for an empty reply that changes nothing.
    static func output(for body: Data, scope: AgentEditScope, writable: [URL] = alwaysWritable) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let tool = object["tool_name"] as? String, let key = pathKeys[tool],
            let input = object["tool_input"] as? [String: Any],
            let given = input[key] as? String, !given.isEmpty,
            let reason = EditScopeCheck.refusal(
                ofEditing: given,
                cwd: object["cwd"] as? String,
                scope: scope,
                writable: writable
            )
        else { return nil }
        return deny(reason)
    }

    private static func deny(_ reason: String) -> Data? {
        let output: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": reason,
            ]
        ]
        // Only strings in dictionaries: serialization cannot fail.
        return try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
