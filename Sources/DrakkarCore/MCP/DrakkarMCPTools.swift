import Foundation

/// The tools Drakkar's MCP server offers agents: workspaces for parallel tasks and facts about them.
///
/// The wording was tried on Claude Code 2.1.300: with it the agent puts every task of "split this
/// into three tasks and do them in parallel" into one `create_workspaces` call with sensible names
/// and types. MCP tools load lazily through tool search there, so names and descriptions decide
/// whether the agent finds them. None of the tools merges, deletes or pushes: that stays with the user.
package enum DrakkarMCPTools {
    package static let createWorkspaces = "create_workspaces"
    package static let listWorkspaces = "list_workspaces"
    package static let workspaceStatus = "workspace_status"
    package static let workspaceInfo = "workspace_info"

    /// Every tool name, for checking a `tools/call` before it reaches the handler.
    package static let names: Set<String> = [createWorkspaces, listWorkspaces, workspaceStatus, workspaceInfo]

    /// Returns the tool definitions for `tools/list`.
    ///
    /// - Parameter branchTypes: The branch types from Settings, the values `type` accepts; an empty
    ///   list leaves `type` free.
    /// - Returns: `create_workspaces`, `list_workspaces`, `workspace_status`, `workspace_info`.
    package static func definitions(branchTypes: [String]) -> [MCPTool] {
        [
            MCPTool(
                name: createWorkspaces,
                description: "Create Drakkar workspaces to work on tasks in parallel. Each workspace is a new git "
                    + "worktree under the current one, on its own branch `type/name` with its own Claude agent that "
                    + "starts working on the task immediately; the user reviews it against the current branch and "
                    + "merges it from Drakkar's sidebar. Use when the user asks to split work into tasks, do things "
                    + "in parallel, or hand a task off to a separate workspace, and for any task whose result is a "
                    + "branch of its own to review and merge, a sub-task of the current one included. Scratch work "
                    + "whose result comes back into the current branch fits a subagent's worktree instead. Pass ALL "
                    + "tasks in a single call.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "tasks": [
                            "type": "array",
                            "minItems": 1,
                            "description": "One entry per task. All tasks go in one call.",
                            "items": taskSchema(branchTypes: branchTypes),
                        ]
                    ],
                    "required": ["tasks"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: listWorkspaces,
                description: "List this workspace, its parent, its child workspaces and their siblings: branch, task, "
                    + "whether the agent is working, commits ahead, uncommitted files, setup and whether it is merged.",
                inputSchema: emptySchema
            ),
            MCPTool(
                name: workspaceStatus,
                description: "Get the status of one workspace: whether its agent is working, idle or waiting for "
                    + "input, commits, changed files, setup errors and whether it is merged.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "workspace": ["type": "string", "description": "Workspace id, e.g. ws-4."]
                    ],
                    "required": ["workspace"],
                ]
            ),
            MCPTool(
                name: workspaceInfo,
                description: "Information about the current workspace: id, branch, base branch and linked "
                    + "repositories.",
                inputSchema: emptySchema
            ),
        ]
    }

    private static let emptySchema: LSPAny = ["type": "object", "properties": [:]]

    private static func taskSchema(branchTypes: [String]) -> LSPAny {
        var type: [String: LSPAny] = [
            "type": "string",
            "description": "Kind of change; becomes the branch prefix.",
        ]
        if !branchTypes.isEmpty {
            type["enum"] = .array(branchTypes.map(LSPAny.string))
        }
        return [
            "type": "object",
            "properties": [
                "task": [
                    "type": "string",
                    "description": .string(
                        "Full self-contained instructions for the agent in the new workspace. "
                            + "It does not see this conversation."
                    ),
                ],
                "name": [
                    "type": "string",
                    "pattern": "^[a-z0-9]+(-[a-z0-9]+)*$",
                    "description": .string(
                        "Short kebab-case name, 2-4 words, English; becomes the branch name after "
                            + "the type, e.g. login-form."
                    ),
                ],
                "type": .object(type),
                "base": [
                    "type": "string",
                    "description": .string(
                        "Where to start: omit, or \"\(WorkspaceTaskArguments.parentKeyword)\", for the current "
                            + "workspace's branch; \"\(WorkspaceTaskArguments.mainKeyword)\" for the branch of the "
                            + "project's main folder, each repository's own in a linked workspace. Anything else is a "
                            + "branch or commit, e.g. origin/main; the main folder's branch by name, or main when no "
                            + "branch main exists, means \(WorkspaceTaskArguments.mainKeyword)."
                    ),
                ],
                "also_in": [
                    "type": "string",
                    "description": .string(
                        "Name of another project open in Drakkar to create the same branch in, for a "
                            + "task that spans both repositories (e.g. backend and frontend). Only projects "
                            + "listed by workspace_info."
                    ),
                ],
                "repos": [
                    "type": "array",
                    "items": ["type": "string"],
                    "description": .string(
                        "Repositories this task changes. For a linked workspace list only the ones the task "
                            + "needs; omit to use all linked repositories."
                    ),
                ],
            ],
            "required": ["task", "name", "type"],
            "additionalProperties": false,
        ]
    }
}
