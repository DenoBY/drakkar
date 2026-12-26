#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The tools Drakkar's MCP server offers agents: workspaces for parallel tasks and facts about them.
///
/// The wording was tried on Claude Code 2.1.300: with it the agent puts every task of "split this
/// into three tasks and do them in parallel" into one `create_workspaces` call with sensible names
/// and types. MCP tools load lazily through tool search there, so names and descriptions decide
/// whether the agent finds them. Only `merge_workspace` and `delete_workspace` end a workspace, and only
/// when the user asks; none pushes.
package enum DrakkarMCPTools {
    package static let createWorkspaces = "create_workspaces"
    package static let listWorkspaces = "list_workspaces"
    package static let workspaceStatus = "workspace_status"
    package static let workspaceInfo = "workspace_info"
    package static let mergeWorkspace = "merge_workspace"
    package static let deleteWorkspace = "delete_workspace"
    package static let addWorkspaceProject = "add_workspace_project"
    package static let messageWorkspace = "message_workspace"

    /// The error of any of Drakkar's tools called from the pane `agentID` Drakkar does not know.
    package static func noPane(_ agentID: String) -> String {
        "Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools."
    }

    /// The error of a call to a tool Drakkar does not offer this agent.
    package static func noTool(_ tool: String) -> String {
        "Drakkar has no tool \(tool)."
    }

    /// The error of a call by the agent of Scratch to a tool of projects' workspaces or their settings.
    package static func notInScratch(_ tool: String) -> String {
        "\(tool) isn't for you, the agent in Scratch: Scratch is away from projects and workspaces."
    }

    /// The error of a call by the agent of Scratch to a tool it does not have: why for a tool of workspaces.
    package static func scratchRefusal(_ tool: String) -> String {
        names.union(WorkspaceSettingsMCPTools.names).contains(tool) ? notInScratch(tool) : noTool(tool)
    }

    /// The error of a workspace tool's call by an agent whose tab is in `folder`, which `project` no longer lists.
    package static func notListed(_ folder: String, project: String) -> String {
        "This agent runs in \(folder), which is no workspace \(project) lists any more: it cannot use Drakkar's "
            + "workspace tools."
    }

    /// The error of a tool the host of the agent's machine did not run, `reason` why.
    package static func hostDidNotRun(_ tool: String, reason: String) -> String {
        "Drakkar's host did not run \(tool): \(reason)"
    }

    /// The error of a tool the host of the agent's machine may have run without saying so: `check` shows whether it
    /// did.
    package static func outcomeUnknown(_ tool: String, check: String) -> String {
        "Whether \(tool) went through is unknown: Drakkar's host did not say. Check it with \(check)."
    }

    /// Every tool name, for checking a `tools/call` before it reaches the handler.
    package static let names: Set<String> = [
        createWorkspaces, listWorkspaces, workspaceStatus, workspaceInfo, mergeWorkspace, deleteWorkspace,
        addWorkspaceProject, messageWorkspace,
    ]

    /// Returns the tool definitions for `tools/list`.
    ///
    /// - Parameters:
    ///   - branchTypes: The branch types from Settings, the values `type` accepts; an empty list leaves
    ///     `type` free.
    ///   - agents: The agents whose synced files the descriptions name.
    ///   - offered: The agents a task may name, when there is a choice.
    /// - Returns: `create_workspaces`, `list_workspaces`, `workspace_status`, `workspace_info`,
    ///   `merge_workspace`, `delete_workspace`, `add_workspace_project`, `message_workspace`.
    package static func definitions(
        branchTypes: [String],
        agents: AgentRegistry,
        offered: [AgentKind] = AgentKind.offered
    ) -> [MCPTool] {
        [
            MCPTool(
                name: createWorkspaces,
                description: "Create Drakkar workspaces to work on tasks in parallel. Each workspace is a new git "
                    + "worktree on its own branch `type/name` with its own agent that starts working on the "
                    + "task immediately; in a project of several repositories, a worktree of each project its task "
                    + "names, all on that branch. Use when the user asks to split work into tasks, do things in "
                    + "parallel, or hand a task off to a separate workspace. Pass ALL tasks in a single call. For a "
                    + "task of the Drakkar backlog, pass its number as backlog_task: the task goes in progress there.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "tasks": [
                            "type": "array",
                            "minItems": 1,
                            "description": "One entry per task. All tasks go in one call.",
                            "items": taskSchema(branchTypes: branchTypes, offered: offered),
                        ]
                    ],
                    "required": ["tasks"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: listWorkspaces,
                description: "List this workspace, its parent, its child workspaces and their siblings: branch, task, "
                    + "whether the agent is working or at the usage limit (agent: limit, with resets_at when known), "
                    + agentStatusWords + "commits ahead, uncommitted files, " + setupWords
                    + "whether it is merged and, once its agent finished, hit the usage limit, paused for its "
                    + "background work or was interrupted, its last report (result). In a project of several "
                    + "repositories each one's projects too, with the branch, commits ahead and uncommitted files of "
                    + "each (projects).",
                inputSchema: emptySchema
            ),
            MCPTool(
                name: workspaceStatus,
                description: "Get the status of one workspace: whether its agent is working, idle, waiting for "
                    + "input or at the usage limit (agent: limit, with resets_at when known), " + agentStatusWords
                    + "commits, changed files (diff), " + setupWords + "whether it is merged and, once its agent "
                    + "finished, hit the usage limit (outcome: limit, with resets_at when known), paused for its "
                    + "background work or was interrupted, its last report (result). In a project of several "
                    + "repositories its projects too, with the branch, commits ahead and changed files of each "
                    + "(projects). A workspace still being created is status setting_up, with the files copied so far "
                    + "(copied_files).",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "workspace": [
                            "type": "string",
                            "description": "Workspace name as list_workspaces gives it, e.g. login-form.",
                        ]
                    ],
                    "required": ["workspace"],
                ]
            ),
            MCPTool(
                name: workspaceInfo,
                description: "Information about the current workspace: name, branch, base branch and synced "
                    + "files Drakkar could not read, with why; side \"snapshot\" is "
                    + "Drakkar's own copy, not for the agent to fix. In a project of several repositories: the "
                    + "projects you may change here, each with its path, base and branch (projects), and the others, "
                    + "which you read in place, read-only, at their original paths (read_only). In a workspace an agent "
                    + "created, that agent while it is open (creator): its workspace and its session as list_workspaces "
                    + "gives them.",
                inputSchema: emptySchema
            ),
            mergeDefinition(agents: agents),
            deleteDefinition,
            addProjectDefinition,
            messageDefinition,
        ]
    }

    /// What `list_workspaces` and `workspace_status` say the words of the agent's state are.
    private static let agentStatusWords =
        "what Drakkar's sidebar row says of it (agent_status, such as needs you · 2 tabs or No tab open; on a machine "
        + "no Drakkar window shows, the agent's state), what the agent asks or does (agent_detail), "
        + "its session where your own message tool reaches it (session, its name; session_address, the exact address to "
        + "message it at), "

    /// What `list_workspaces` and `workspace_status` say the words of a workspace's setup are.
    private static let setupWords =
        "setup (waiting_for_approval, running, failed with the end of its output as setup_error, stopped, skipped, "
        + "not_run or ok), the full setup while it runs, failed or was stopped (full_setup), "

    /// `merge_workspace`: what Merge in Drakkar's Review does, for when the user asks the agent to merge.
    private static func mergeDefinition(agents: AgentRegistry) -> MCPTool {
        MCPTool(
            name: mergeWorkspace,
            description: "Merge a Drakkar workspace's branch into the branch it merges into (its parent "
                + "workspace's, else the branch it was made from), as Merge in Drakkar's Review does: a merge commit, "
                + "checked for conflicts first, carrying the workspace's synced files (\(syncedExamples(agents))); a "
                + "branch checked out in another workspace or folder is not merged into. Use "
                + "ONLY when the user asks you to merge; never on your own initiative. An agent in a workspace may "
                + "merge only its own workspace and its child workspaces; the agent in the main checkout may merge any "
                + "workspace of the project. A workspace with uncommitted changes or a working agent is not merged. On "
                + "conflicts nothing is merged and the answer says how to resolve them; call it again once they are "
                + "resolved. In a project of several repositories it merges each project of the workspace that has "
                + "commits into the branch that project was made from: all are checked for conflicts first, then all are "
                + "merged or none, and the answer goes project by project.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "workspace": [
                        "type": "string",
                        "description": .string(
                            "Workspace name as list_workspaces gives it, e.g. login-form; omit for your own workspace."
                        ),
                    ],
                    "delete": [
                        "type": "boolean",
                        "description": .string(
                            "Delete the workspace and its branch after the merge, only if the user asked for that; "
                                + "your own workspace goes when you finish your turn. It stays when anything would be "
                                + "lost, and the answer says why."
                        ),
                    ],
                    "title": [
                        "type": "string",
                        "description": .string(
                            "Title of the merge commit, `Merge <branch>: <title>`: one line, at most "
                                + "\(ChildMergeMessage.titleLimit) characters, saying what the branch did as a whole, "
                                + "e.g. Add the login form; omit for the subject of the branch's first commit."
                        ),
                    ],
                ],
                "additionalProperties": false,
            ]
        )
    }

    /// Each agent's first synced file and first synced folder, such as `CLAUDE.md, .claude`.
    private static func syncedExamples(_ agents: AgentRegistry) -> String {
        agents.fileSets.flatMap { files in
            [files.roots.first { !files.folders.contains($0) }, files.roots.first { files.folders.contains($0) }]
                .compactMap(\.self)
        }.joined(separator: ", ")
    }

    /// `delete_workspace`: what Delete in Drakkar's Review does, without a merge, for when the user asks the
    /// agent to delete a workspace.
    private static let deleteDefinition = MCPTool(
        name: deleteWorkspace,
        description: "Delete a Drakkar workspace and its branch as Delete in Drakkar's Review does: its folder goes "
            + "to Drakkar's trash, which the user can undo. Use ONLY when the user asks you to delete it; never on "
            + "your own initiative. An agent in a workspace may delete only its own workspace and its child "
            + "workspaces; the agent in the main checkout may delete any workspace of the project. Anything that "
            + "would be lost or still runs there keeps it, and the answer says why. In a project of several "
            + "repositories it deletes the worktrees and branches of all the workspace's projects together, and the "
            + "answer goes project by project.",
        inputSchema: [
            "type": "object",
            "properties": [
                "workspace": [
                    "type": "string",
                    "description": .string(
                        "Workspace name as list_workspaces gives it, e.g. login-form; omit for your own workspace, "
                            + "which goes when you finish your turn."
                    ),
                ]
            ],
            "additionalProperties": false,
        ]
    )

    /// `add_workspace_project`: what Add project in the workspace row's menu does, for an agent whose task
    /// needs a project its workspace lacks.
    private static let addProjectDefinition = MCPTool(
        name: addWorkspaceProject,
        description: "Add a project to a Drakkar workspace in a project of several repositories: a worktree of it "
            + "on the workspace's branch, started from the branch of the project's main folder, with the project's "
            + "setup. The projects a workspace lacks are read-only for you; add one when your task needs to change "
            + "it. An agent in a workspace may add to its own workspace and its child workspaces; the agent in the "
            + "main checkout to any workspace of the project.",
        inputSchema: [
            "type": "object",
            "properties": [
                "project": [
                    "type": "string",
                    "description": "Project name as workspace_info gives it, e.g. api.",
                ],
                "workspace": [
                    "type": "string",
                    "description": .string(
                        "Workspace name as list_workspaces gives it, e.g. login-form; omit for your own workspace."
                    ),
                ],
            ],
            "required": ["project"],
            "additionalProperties": false,
        ]
    )

    private static let messageDefinition = MCPTool(
        name: messageWorkspace,
        description: "Message the agent of a Drakkar workspace you created: to answer its question, correct it or give "
            + "it more to do. From a workspace an agent created, message that agent back, by the workspace "
            + "workspace_info gives as creator. It gets the message once its turn ends and starts a new one with it. "
            + "When list_workspaces gives a session for it, use your own tool for messaging sessions instead: that "
            + "reaches it mid-turn too. The final message of your turn goes to your creator by itself: do not send it.",
        inputSchema: [
            "type": "object",
            "properties": [
                "workspace": [
                    "type": "string",
                    "description": "Workspace name as list_workspaces gives it, e.g. login-form.",
                ],
                "text": [
                    "type": "string",
                    "description": .string(
                        "The message, at most \(WorkspaceMessage.maxText) characters. Its reader does not see your "
                            + "conversation."
                    ),
                ],
            ],
            "required": ["workspace", "text"],
            "additionalProperties": false,
        ]
    )

    private static let emptySchema: JSONValue = ["type": "object", "properties": [:]]

    private static func taskSchema(branchTypes: [String], offered: [AgentKind]) -> JSONValue {
        var type: [String: JSONValue] = [
            "type": "string",
            "description": "Kind of change; becomes the branch prefix.",
        ]
        if !branchTypes.isEmpty {
            type["enum"] = .array(branchTypes.map(JSONValue.string))
        }
        var properties: [String: JSONValue] = [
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
                    "Short kebab-case name, 2-4 words, English, not taken by another workspace of the "
                        + "project; becomes the branch name after the type, e.g. login-form, and the name "
                        + "Drakkar's tools know the workspace by."
                ),
            ],
            "type": .object(type),
            "backlog_task": [
                "type": "integer",
                "minimum": 1,
                "description": .string(
                    "The number of the Drakkar backlog task this workspace is for, 12 for task #12; the task "
                        + "goes in progress in the workspace. Take type from the task's label: bug → fix, "
                        + "feature or idea → feature, chore → chore. Keep the number out of name."
                ),
            ],
            "base": [
                "type": "string",
                "description": .string(
                    "Where to start: omit, or \"\(WorkspaceTaskArguments.parentKeyword)\", for the current "
                        + "workspace's branch; \"\(WorkspaceTaskArguments.mainKeyword)\" for the branch of the "
                        + "project's main folder. Anything else is a "
                        + "branch or commit, e.g. origin/main; the main folder's branch by name, or main when no "
                        + "branch main exists, means \(WorkspaceTaskArguments.mainKeyword). In a project of "
                        + "several repositories it holds for each project the task names: "
                        + "\(WorkspaceTaskArguments.parentKeyword) is the project's branch in the current "
                        + "workspace, which first gets a project it lacks; \(WorkspaceTaskArguments.mainKeyword) "
                        + "the branch of the project's main folder; a branch or commit must exist in every one."
                ),
            ],
            "projects": [
                "type": "array",
                "minItems": 1,
                "items": ["type": "string"],
                "description": .string(
                    "Required in a project of several repositories, and only there: the projects this task "
                        + "changes, by name as workspace_info gives them, e.g. [\"api\", \"web\"]. The workspace "
                        + "gets a worktree of each; the agent there reads the other projects in place, read-only."
                ),
            ],
        ]
        if offered.count > 1 {
            properties["agent"] = [
                "type": "string",
                "enum": .array(offered.map { .string($0.name) }),
                "description": .string(
                    "The agent that works on the task; omit for your own. Name another only when the user asks for it."
                ),
            ]
        }
        return [
            "type": "object",
            "properties": .object(properties),
            "required": ["task", "name", "type"],
            "additionalProperties": false,
        ]
    }
}
