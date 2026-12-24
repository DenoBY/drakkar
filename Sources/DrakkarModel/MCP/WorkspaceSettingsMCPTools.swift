#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The workspace settings tools of Drakkar's MCP server: save what a new workspace runs and copies, read
/// the settings with each workspace's last runs and the guide to a good setup, run a workspace's setup or
/// full setup, and try the setup in a trial workspace.
///
/// The caller is the agent of a Drakkar pane, whichever agent it is; the settings are those of that
/// pane's project, or in a folder of several repositories those of the project `project` names.
/// `save_workspace_settings` saves where the project keeps them now, on this Mac or in
/// `.drakkar/workspace/workspace.json`. The copy list applies at once, but for entries whose files git sees, which wait
/// for the user's Allow; a change of the commands is a request (``WorkspaceCommandsRequest``): what works goes on
/// working until the user allows it in Drakkar. On a project on several machines the agent may ask for an entry every
/// machine keeps the same, which waits for the user's Allow too; it never takes a shared entry back.
/// `workspace_settings` and `workspace_setup_guide` change nothing; `run_workspace_setup` and `try_workspace_setup` run
/// only a setup the user allowed.
package enum WorkspaceSettingsMCPTools {
    package static let saveWorkspaceSettings = "save_workspace_settings"
    package static let workspaceSettings = "workspace_settings"
    package static let runWorkspaceSetup = "run_workspace_setup"
    /// Setup and teardown of a trial workspace, which the setup request has an agent call.
    package static let tryWorkspaceSetup = "try_workspace_setup"
    /// The rules of a good setup, which an agent reads before it saves settings.
    package static let workspaceSetupGuide = "workspace_setup_guide"

    /// Every tool name, for checking a `tools/call` before it reaches the handler.
    package static let names: Set<String> = [
        saveWorkspaceSettings, workspaceSettings, runWorkspaceSetup, tryWorkspaceSetup, workspaceSetupGuide,
    ]

    /// The `project` argument every tool but the guide takes.
    private static let projectProperty: JSONValue = [
        "type": "string",
        "description": .string(
            "Only in a folder of several repositories: the project's name, as workspace_info lists it; "
                + "omit for the folder itself."
        ),
    ]

    /// Returns the tool definitions for `tools/list`.
    ///
    /// - Parameter agents: The agents whose synced files the descriptions name.
    /// - Returns: `save_workspace_settings`, `workspace_settings`, `run_workspace_setup`,
    ///   `try_workspace_setup`, `workspace_setup_guide`.
    package static func definitions(agents: AgentRegistry) -> [MCPTool] {
        [
            saveDefinition(agents: agents),
            settingsDefinition(agents: agents),
            runDefinition,
            tryDefinition,
            guideDefinition,
        ]
    }

    private static func saveDefinition(agents: AgentRegistry) -> MCPTool {
        MCPTool(
            name: saveWorkspaceSettings,
            description: "Save this project's Drakkar workspace settings: the setup command run in each new "
                + "workspace, the full setup command run in a workspace only on request, the teardown command "
                + "run a couple of minutes after a workspace is deleted, and the "
                + "list of untracked files and folders new workspaces and agent copies get. Use only when "
                + "the user asks you, the agent, to set up workspaces for this project, or Drakkar's workspace "
                + "setup request does. Read workspace_setup_guide first. Saves where the project keeps its "
                + "workspace settings: on this Mac or in .drakkar/workspace/workspace.json. The copy list applies at once, "
                + "but for entries whose files git sees, which wait for the user's Allow; a change of the "
                + "commands waits for the user's Allow in Drakkar, and until then the commands work as before "
                + "(a new one does not run). A second change builds on the one that waits. A field you leave out stays "
                + "as it is. On a "
                + "project on several machines shared asks for entries kept the same on every machine, which "
                + "wait for the user's Allow.",
            inputSchema: [
                "type": "object",
                "properties": saveProperties(agents: agents),
                "additionalProperties": false,
            ]
        )
    }

    private static func saveProperties(agents: AgentRegistry) -> JSONValue {
        [
            "project": projectProperty,
            "setup": [
                "type": "string",
                "description": .string(
                    "Shell command run in each new workspace's folder, such as `npm ci`; "
                        + "\"\" for none."
                ),
            ],
            "full_setup": [
                "type": "string",
                "description": .string(
                    "Shell command that brings a workspace made with the light setup to the full one, "
                        + "such as `bash .drakkar/workspace/db-from-main.sh`; it runs in the workspace's folder "
                        + "only when the user asks; \"\" for none."
                ),
            ],
            "teardown": [
                "type": "string",
                "description": .string(
                    "Shell command run a couple of minutes after a workspace is deleted, in its folder "
                        + "moved to Drakkar's trash; \"\" for none."
                ),
            ],
            "copy": copyProperty(agents: agents),
            "shared": sharedProperty(agents: agents),
        ]
    }

    private static func copyProperty(agents: AgentRegistry) -> JSONValue {
        let presets = agents.rootsSentence(slash: false)
        return [
            "type": "array",
            "items": [
                "anyOf": [
                    ["type": "string"],
                    [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string"],
                            "mode": ["type": "string", "enum": ["copy", "sync"]],
                        ],
                        "required": ["path", "mode"],
                        "additionalProperties": false,
                    ],
                ]
            ],
            "description": .string(
                "The whole copy list, replacing its copy and sync entries: paths relative to "
                    + "the project root. A string is a copy entry and may be a gitignore pattern, "
                    + "such as `.env*` or `vendor/` (every vendor folder; `/vendor/` only the one at "
                    + "the root); an object gives the mode: {\"path\": \"notes/\", "
                    + "\"mode\": \"sync\"} (or \"copy\"). \(presets) you leave out keep their mode. "
                    + "A sync entry Drakkar cannot "
                    + "sync is not saved, an entry that waits for the user's Allow is, and the answer "
                    + "names both. .drakkar/workspace/ is left out: Drakkar brings it itself. An entry "
                    + "workspace_settings marks `shared` the user keeps the same on every machine: it "
                    + "stays, named or not."
            ),
        ]
    }

    private static func sharedProperty(agents: AgentRegistry) -> JSONValue {
        // An agent's settings folder part, the line an agent most often asks every machine to keep the same.
        let sharedExample =
            agents.settingsFolders.first.flatMap { folder in folder.leading.first.map { folder.shownPath + $0 + "/" } }
            ?? "docs/"
        return [
            "type": "array",
            "items": [
                "anyOf": [
                    ["type": "string"],
                    [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string"],
                            "mode": ["type": "string", "enum": ["copy", "sync"]],
                        ],
                        "required": ["path", "mode"],
                        "additionalProperties": false,
                    ],
                ]
            ],
            "description": .string(
                "Only on a project on several machines (on one, the save is refused): entries to keep "
                    + "the same on every machine, as copy takes them, such as {\"path\": "
                    + "\"\(sharedExample)\", \"mode\": \"sync\"}. Each names one file or folder and "
                    + "waits for the user's Allow in "
                    + "Workspace settings: until then it is not shared and nothing syncs. It adds: "
                    + "entries shared already stay, and only the user takes one back. What each "
                    + "machine keeps its own is refused: an agent's settings folder whole, its local "
                    + "settings and agent copies, and .git."
            ),
        ]
    }

    private static func settingsDefinition(agents: AgentRegistry) -> MCPTool {
        let presets = agents.rootsSentence(slash: false)
        return MCPTool(
            name: workspaceSettings,
            description: "Read-only: this project's Drakkar workspace settings as Drakkar applies them (where "
                + "they are stored, setup, full setup, teardown, the copy list with each entry's mode, \(presets) "
                + "synced without an entry or removed, what Drakkar brings into workspaces itself, a change of the "
                + "commands and copy entries waiting for the user's Allow, the entries asked to be kept the same on "
                + "every machine "
                + "that wait, and on the user's Mac the machines of a project on several) and the last setup, full setup and teardown run of each "
                + "workspace "
                + "(outcome, duration, the end of the output). In a folder of several repositories without "
                + "project: the folder's own and each project's place in the folder, ports, whether it has a "
                + "setup and its last runs. Use when the user "
                + "asks you, the agent, to check, review or diagnose the workspace setup. It changes nothing: "
                + "tell the user what you would change before you fix it with save_workspace_settings or by "
                + "editing the scripts in .drakkar/workspace/.",
            inputSchema: [
                "type": "object",
                "properties": ["project": projectProperty],
                "additionalProperties": false,
            ]
        )
    }

    private static var runDefinition: MCPTool {
        MCPTool(
            name: runWorkspaceSetup,
            description: "Run this project's setup again in an existing Drakkar workspace, exactly as Drakkar "
                + "runs it: the workspace's environment ($DRAKKAR_WORKSPACE_KEY, $PORT, $DRAKKAR_PORT_BASE…), "
                + "the main checkout's .drakkar/workspace/ scripts, the output kept for workspace_settings. Use when the "
                + "user asks you, the agent, to fix or check the workspace setup. It runs only a setup the user "
                + "allowed; while a command you saved waits for the user's Allow it is refused, as it would "
                + "run the old one. A removal alone refuses nothing: the command runs until the user's Allow. An agent "
                + "in a workspace may run its "
                + "own workspace's setup; the agent in the main checkout, that of any workspace of the project. "
                + "In a workspace of several repositories it runs the setup of each of its projects in the "
                + "project's folder, in the folder's order, or only that of project. "
                + "Answers when the setup ends: its outcome, exit status, duration and the end of its output.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "project": [
                        "type": "string",
                        "description": .string(
                            "Only in a workspace of several repositories: the one project whose setup runs; "
                                + "omit for each of them."
                        ),
                    ],
                    "workspace": [
                        "type": "string",
                        "description": .string(
                            "Workspace name as list_workspaces gives it, e.g. login-form; omit for your own workspace."
                        ),
                    ],
                    "full": [
                        "type": "boolean",
                        "description": .string(
                            "true to run the project's full setup instead, only when the user asks for the full one."
                        ),
                    ],
                ],
                "additionalProperties": false,
            ]
        )
    }

    private static var tryDefinition: MCPTool {
        MCPTool(
            name: tryWorkspaceSetup,
            description: "Try this project's workspace setup as a new workspace gets it: Drakkar makes a trial "
                + "workspace named setup-trial-N with no agent, runs its setup, then deletes it as Delete does (to "
                + "the trash with Undo; its teardown runs a couple of minutes later, and workspace_settings shows "
                + "it as the last teardown of a deleted workspace). Use only when the user asks you to set up or "
                + "fix workspaces, or Drakkar's setup request does, and once the user has allowed the commands "
                + "you saved: until then it is refused, as it would try the old ones. A removal alone refuses "
                + "nothing: the command runs until the user's Allow. In a folder of several "
                + "repositories it tries every project with a setup together, or only project. Answers when "
                + "the trial ends: each setup's outcome, exit status and the end of its output, and how the "
                + "Delete went. A trial still running after about 100 s answers that it still runs: call again "
                + "for its outcome, which starts no second trial.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "project": [
                        "type": "string",
                        "description": .string(
                            "Only in a folder of several repositories: the one project to try; omit for "
                                + "every project with a setup."
                        ),
                    ]
                ],
                "additionalProperties": false,
            ]
        )
    }

    private static var guideDefinition: MCPTool {
        MCPTool(
            name: workspaceSetupGuide,
            description: "Read-only: Drakkar's guide to a good workspace setup for this project: what to copy "
                + "or sync, services and data, ports, teardown, what to ask the user, and the trial run; in a "
                + "folder of several repositories also how its projects share infrastructure and connect. "
                + "Read it before saving or changing workspace settings.",
            inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]
        )
    }
}
