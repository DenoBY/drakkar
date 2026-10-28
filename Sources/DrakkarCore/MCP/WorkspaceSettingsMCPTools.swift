import Foundation

/// The workspace settings tools of Drakkar's MCP server: save what a new workspace runs and copies, read
/// the settings with each workspace's last runs, and run a workspace's setup or full setup.
///
/// The caller is the agent of a Drakkar pane, whichever agent it is; the settings are those of that
/// pane's project. `save_workspace_settings` saves where the project keeps them now, on this Mac or in
/// `.drakkar/workspace.json`. The copy list applies at once; the commands are kept apart from
/// the user's own commands and do not run until the user allows them in Drakkar. `workspace_settings`
/// changes nothing; `run_workspace_setup` runs only a setup the user allowed.
package enum WorkspaceSettingsMCPTools {
    package static let saveWorkspaceSettings = "save_workspace_settings"
    package static let workspaceSettings = "workspace_settings"
    package static let runWorkspaceSetup = "run_workspace_setup"
    /// Setup and teardown of a trial workspace, which the setup request has an agent call.
    package static let tryWorkspaceSetup = "try_workspace_setup"

    /// Every tool name, for checking a `tools/call` before it reaches the handler.
    package static let names: Set<String> = [saveWorkspaceSettings, workspaceSettings, runWorkspaceSetup]

    /// Returns the tool definitions for `tools/list`.
    package static func definitions() -> [MCPTool] {
        [
            MCPTool(
                name: saveWorkspaceSettings,
                description: "Save this project's Drakkar workspace settings: the setup command run in each new "
                    + "workspace, the full setup command run in a workspace only on request, the teardown command "
                    + "run a couple of minutes after a workspace is deleted, and the "
                    + "list of untracked files and folders new workspaces and agent copies get. Use only when "
                    + "the user asks you, the agent, to set up workspaces for this project, or Drakkar's workspace "
                    + "setup request does. Saves where the project keeps its workspace settings: on this Mac or in "
                    + ".drakkar/workspace.json. The copy list applies at once; the commands wait for the "
                    + "user's Allow in Drakkar before they run. A field you leave out stays as it is.",
                inputSchema: [
                    "type": "object",
                    "properties": [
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
                                    + "such as `bash .drakkar/db-from-main.sh`; it runs in the workspace's folder "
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
                        "copy": [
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
                                    + "such as `.env*` or `vendor/`; an object gives the mode: {\"path\": \"notes/\", "
                                    + "\"mode\": \"sync\"} (or \"copy\"). CLAUDE.md, .claude and "
                                    + "CLAUDE.local.md you leave out keep their mode. A sync entry Drakkar cannot "
                                    + "sync is not saved, and the answer names it. .drakkar/ is left out: Drakkar "
                                    + "brings it itself."
                            ),
                        ],
                    ],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: workspaceSettings,
                description: "Read-only: this project's Drakkar workspace settings as Drakkar applies them (where "
                    + "they are stored, setup, full setup, teardown, the copy list with each entry's mode, CLAUDE.md, .claude and "
                    + "CLAUDE.local.md synced without an entry or removed, what Drakkar brings into workspaces itself, commands waiting for "
                    + "the user's Allow), the last setup, full setup and teardown run of each workspace "
                    + "(outcome, duration, the end of the output) and the guide to a good setup. Use when the user "
                    + "asks you, the agent, to check, review or diagnose the workspace setup. It changes nothing: "
                    + "tell the user what you would change before you fix it with save_workspace_settings or by "
                    + "editing the scripts in .drakkar/.",
                inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]
            ),
            MCPTool(
                name: runWorkspaceSetup,
                description: "Run this project's setup again in an existing Drakkar workspace, exactly as Drakkar "
                    + "runs it: the workspace's environment ($DRAKKAR_WORKSPACE_KEY, $PORT, $DRAKKAR_PORT_BASE…), "
                    + "the main checkout's .drakkar/ scripts, the output kept for workspace_settings. Use when the "
                    + "user asks you, the agent, to fix or check the workspace setup. It runs only a setup the user "
                    + "allowed; one waiting for the user's Allow is refused. An agent in a workspace may run its "
                    + "own workspace's setup; the agent in the main checkout, that of any workspace of the project. "
                    + "Answers when the setup ends: its outcome, exit status, duration and the end of its output.",
                inputSchema: [
                    "type": "object",
                    "properties": [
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
            ),
        ]
    }
}

/// The arguments of a `save_workspace_settings` call: what to change, checked for shape.
package struct WorkspaceSettingsArguments: Sendable, Hashable {
    /// The setup command, normalized as Drakkar keeps commands.
    package var setup: WorkspaceConfigChange<String>
    /// The teardown command, normalized as Drakkar keeps commands.
    package var teardown: WorkspaceConfigChange<String>
    /// The full setup command, sent as `full_setup`, normalized as Drakkar keeps commands.
    package var fullSetup: WorkspaceConfigChange<String>
    /// The new copied lines, trimmed, without repeats; never `.clear`.
    package var copy: WorkspaceConfigChange<[String]>
    /// The new synced lines, normalized, without repeats: sent with `copy` as `{"path", "mode":
    /// "sync"}`; empty when `copy` is `.unchanged`.
    package var synced: [String]

    package init(
        setup: WorkspaceConfigChange<String> = .unchanged,
        teardown: WorkspaceConfigChange<String> = .unchanged,
        fullSetup: WorkspaceConfigChange<String> = .unchanged,
        copy: WorkspaceConfigChange<[String]> = .unchanged,
        synced: [String] = []
    ) {
        self.setup = setup
        self.teardown = teardown
        self.fullSetup = fullSetup
        self.copy = copy
        self.synced = synced
    }

    /// What is wrong with the arguments, in one sentence for the agent.
    package struct ParseError: Error, Sendable, Hashable {
        package var message: String

        init(_ message: String) {
            self.message = message
        }
    }

    /// Reads the arguments of a `save_workspace_settings` call.
    ///
    /// A field left out, or `null`, is `.unchanged`; a blank command is `.clear`.
    ///
    /// - Parameter arguments: The call's `arguments` as the agent sent them.
    /// - Returns: The changes, or what is wrong with them.
    package static func parse(_ arguments: [String: LSPAny]) -> Result<WorkspaceSettingsArguments, ParseError> {
        let known: Set = ["setup", "full_setup", "teardown", "copy"]
        if let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(
                ParseError("`\(unknown)` is not a workspace setting: pass setup, full_setup, teardown or copy.")
            )
        }
        do {
            let list = try copyList(arguments["copy"])
            let parsed = WorkspaceSettingsArguments(
                setup: try command("setup", in: arguments),
                teardown: try command("teardown", in: arguments),
                fullSetup: try command("full_setup", in: arguments),
                copy: list.map { .set($0.copied) } ?? .unchanged,
                synced: list?.synced ?? []
            )
            if parsed == WorkspaceSettingsArguments() {
                return .failure(ParseError("Pass at least one of setup, full_setup, teardown or copy."))
            }
            return .success(parsed)
        } catch {
            return .failure(error)
        }
    }

    private static func command(_ key: String, in arguments: [String: LSPAny]) throws(ParseError)
        -> WorkspaceConfigChange<String>
    {
        guard let value = arguments[key], !value.isNull else { return .unchanged }
        guard let text = value.stringValue else { throw ParseError("`\(key)` must be a string, \"\" for none.") }
        return WorkspaceConfig.normalizedCommand(text).map { .set($0) } ?? .clear
    }

    /// The copied and synced lines of `copy`; `nil` when it is left out.
    private static func copyList(_ value: LSPAny?) throws(ParseError) -> (copied: [String], synced: [String])? {
        guard let value, !value.isNull else { return nil }
        guard let items = value.arrayValue else {
            throw ParseError("`copy` must be an array of patterns, such as [\".env*\", \"vendor/\"].")
        }
        var copied: [String] = []
        var synced: [String] = []
        for (index, item) in items.enumerated() {
            let (text, mode) = try entry(item, place: "copy[\(index)]")
            let pattern = text.trimmingCharacters(in: .whitespacesAndNewlines)
            try check(pattern, place: "copy[\(index)]")
            switch mode {
            case .copy:
                if !copied.contains(pattern) { copied.append(pattern) }
            case .sync:
                let path = WorkspaceCopyList.normalizedPath(pattern)
                if !synced.contains(path) { synced.append(path) }
            }
        }
        return (copied, synced)
    }

    /// The path and mode of one entry of `copy`: a string is copy; an agent still on the old names may
    /// send `copied` or `synced`.
    private static func entry(_ item: LSPAny, place: String) throws(ParseError) -> (String, CopyMode) {
        if let text = item.stringValue { return (text, .copy) }
        let shape = "\(place) must be a string or {\"path\": \"…\", \"mode\": \"copy\" or \"sync\"}."
        guard let object = item.objectValue, Set(object.keys).isSubset(of: ["path", "mode"]),
            let path = object["path"]?.stringValue
        else { throw ParseError(shape) }
        guard let mode = object["mode"]?.stringValue.flatMap(CopyMode.init(name:)) else {
            throw ParseError(shape)
        }
        return (path, mode)
    }

    private static func check(_ pattern: String, place: String) throws(ParseError) {
        guard !pattern.isEmpty else { throw ParseError("\(place) is empty.") }
        if pattern.hasPrefix("/") || pattern.hasPrefix("~") {
            throw ParseError("\(place) must be relative to the project root, such as `vendor/`.")
        }
        if pattern.split(separator: "/").contains("..") {
            throw ParseError("\(place) must stay inside the project: `..` is not allowed.")
        }
        // A copy pattern reaches git's arguments, where a word starting with `-` must never read as an option.
        if pattern.hasPrefix("-") {
            throw ParseError("\(place) must be a pattern, not an option starting with `-`.")
        }
    }
}
