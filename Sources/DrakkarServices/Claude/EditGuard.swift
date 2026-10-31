import DrakkarCore
import Foundation
import Synchronization

/// Returns the folders the agent in the pane `agentID` may edit files in; `nil` lets it edit anywhere,
/// as the main checkout's agent does.
package typealias EditScopeProvider = @Sendable (_ agentID: String) async -> AgentEditScope?

/// Refuses Claude Code's `PreToolUse` of a file-editing tool whose file lies outside the agent's
/// ``AgentEditScope``.
///
/// Only the tools that name the file they write are checked: `Edit`, `Write`, `MultiEdit`
/// (`tool_input.file_path`) and `NotebookEdit` (`tool_input.notebook_path`); Bash is not parsed.
/// The folders Claude Code writes in its normal work (plans, memory, todos) and the temporary folders
/// stay writable: they hold none of the project's files. The rest of Claude Code's folder does not:
/// its settings and `CLAUDE.md` steer every agent, the main checkout's included.
///
/// The guard fails open on purpose: an edit Drakkar does not answer within the hook's timeout, or one
/// made through Bash, goes unchecked; it stops an agent's accidental edits, not a hostile agent.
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
        ["plans", "projects", "todos"].map { home.root.appending(path: $0, directoryHint: .isDirectory) } + [
            FileManager.default.temporaryDirectory,
            URL(filePath: "/tmp", directoryHint: .isDirectory),
        ]
    }

    /// True for a `PreToolUse` of a tool the guard checks.
    static func checks(_ event: ClaudeHookEvent) -> Bool {
        guard event.name == .preToolUse, let tool = event.toolName else { return false }
        return pathKeys[tool] != nil
    }

    /// Returns the hook's JSON output refusing the edit in `body`, `nil` when the edit may go ahead.
    ///
    /// A relative path is taken from the hook's `cwd`, or the workspace's folder without one. The file
    /// may be edited when it lies in the scope's folders, or in a `writable` one but not in a read-only
    /// folder of the scope. Both its path with `..` removed and with links followed must pass, so
    /// neither a link in the workspace nor `..` reaches the main checkout.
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
            let given = input[key] as? String, !given.isEmpty
        else { return nil }
        let cwd =
            (object["cwd"] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil }
            ?? scope.folders.first.map(WorkspaceEnvironment.path(of:)) ?? "/"
        let own = resolved(scope.folders + scope.extraFolders)
        let readOnly = resolved(scope.readOnly)
        let open = resolved(writable)
        func within(_ folders: [String], _ path: String) -> Bool {
            folders.contains { AgentEditScope.contains($0, path) }
        }
        let paths = spellings(of: given, cwd: cwd)
        let allowed = paths.allSatisfy { path in
            within(own, path) || (!within(readOnly, path) && within(open, path))
        }
        guard !allowed else { return nil }
        let project = scope.projectsLeftOut.first { project in
            let folder = resolved([project])
            return paths.contains { within(folder, $0) }
        }
        return deny(scope.refusal(of: given, inProject: project, isRootFile: isRootFile(paths, of: scope)))
    }

    /// True when `paths`, the spellings of one file, reach a file of the scope's shared root outside its
    /// projects: through a link in the workspace's folder or in place.
    private static func isRootFile(_ paths: [String], of scope: AgentEditScope) -> Bool {
        guard let shared = scope.sharedRoot else { return false }
        let root = resolved([shared.root])
        let projects = resolved(shared.projects)
        return paths.contains { path in
            root.contains { AgentEditScope.contains($0, path) }
                && !projects.contains { AgentEditScope.contains($0, path) }
        }
    }

    private static func resolved(_ folders: [URL]) -> [String] {
        folders.map { lexical(ClaudeHome.realPath(of: $0)) }
    }

    /// The file's path with `..` removed before links are followed, and after.
    static func spellings(of given: String, cwd: String) -> [String] {
        let expanded = (given as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : cwd + "/" + expanded
        let plain = URL(filePath: lexical(absolute), directoryHint: .notDirectory)
        let raw = URL(filePath: absolute, directoryHint: .notDirectory)
        return [ClaudeHome.realPath(of: plain), ClaudeHome.realPath(of: raw)].map(lexical)
    }

    /// `path` with empty, `.` and `..` components removed without touching the disk.
    static func lexical(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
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

/// The edit scope provider, set once the app store is ready and read by every connection.
final class EditScopeSource: Sendable {
    private let provider = Mutex<EditScopeProvider?>(nil)

    func set(_ provider: @escaping EditScopeProvider) {
        self.provider.withLock { $0 = provider }
    }

    var isSet: Bool {
        provider.withLock { $0 != nil }
    }

    /// The reply to the `PreToolUse` `body` of the pane `agentID`: a refusal, or an empty reply.
    func response(agentID: String, body: Data) async -> Data {
        guard let provider = provider.withLock({ $0 }), let scope = await provider(agentID),
            let output = EditGuard.output(for: body, scope: scope)
        else { return HTTPStatus.ok.response }
        return HTTPStatus.ok.response(json: output)
    }
}
