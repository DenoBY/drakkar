import Foundation

/// The automation and connection tools of Drakkar's MCP server: what an agent in a pane saves, lists and runs.
///
/// What an agent saves is written to Drakkar's folders on this Mac, not to a repository, and runs only after the
/// user's Allow in Settings; the agent cannot allow it. An agent of a project reaches the automations of that project;
/// the agent of Scratch reaches them all, with `project` naming where one belongs. Connections are shared by every
/// project, so any agent can only propose them. No tool takes a secret's value: settings name it as `${NAME}`.
package enum AutomationMCPTools {
    package static let automationSave = "automation_save"
    package static let automationList = "automation_list"
    package static let automationRun = "automation_run"
    package static let automationResult = "automation_result"
    package static let automationRuns = "automation_runs"
    package static let connectionSave = "connection_save"
    package static let connectionList = "connection_list"
    package static let connectionDelete = "connection_delete"

    /// Every automation and connection tool name.
    package static let names: Set<String> = [
        automationSave, automationList, automationRun, automationResult, automationRuns, connectionSave,
        connectionList, connectionDelete,
    ]

    /// How many runs `automation_runs` lists without `limit`.
    package static let runsListed = 20

    /// The most runs `automation_runs` lists: as many as Drakkar keeps of an automation.
    package static let mostRunsListed = 100

    /// The argument of `connection_save` that files the connection in a folder; it is no part of the connection.
    package static let folderKey = "folder"

    /// The argument of `connection_save` that renames the connection `name` names.
    package static let newNameKey = "new_name"

    /// The argument of `automation_save` that only the agent of Scratch has: an agent of a project works in its own.
    package static let projectKey = "project"

    /// The arguments `automation_save` takes from any agent.
    package static let saveKeys: Set<String> = [
        "automation", "name", "prompt", "when", "missed_within_hours", "run_first", "run_after", "secret_from",
        "show_in_inbox", "model", "tools", "files", "delete_files",
    ]

    private static let onlyWhenAsked = " Use only when the user asks for an automation or for a change to one."
    private static let allowNote =
        " It is saved in a folder on this Mac, not in your branch or the repository, and neither its new nor its old "
        + "version runs until the user clicks Allow in Settings › Automations. You, the agent, can't allow it: name "
        + "where to allow it and stop; run it when the user comes back to you."

    private static let reportNote =
        " When you, the agent, write the prompt, don't set a format for problems inside `body`: a run reports through "
        + "inbox_report, where each problem is a `plan` point with `group`, `severity`, `tag`, `summary`, "
        + "`solution` and `detail`, and `body` is only the overall conclusion."

    private static let automationProperty: JSONValue = [
        "type": "string",
        "description": "The automation's folder or name, as automation_list shows it.",
    ]

    /// Returns the tool definitions for `tools/list`.
    ///
    /// - Parameter inScratch: Whether the caller is the agent of Scratch, which has no project of its own.
    /// - Returns: The definitions.
    package static func definitions(inScratch: Bool = false) -> [MCPTool] {
        let whose = inScratch ? "all the automations of this Mac" : "the automations of this project"
        return [
            MCPTool(
                name: automationSave,
                description: "Create or change a Drakkar automation: a prompt that an agent runs on a schedule or by "
                    + "hand, leaving its result in the Inbox. Without `automation` it creates one; with it, fields you "
                    + "leave out stay as they are and null clears an optional one. An automation is a folder with "
                    + "skills/<name>/SKILL.md and any scripts: `files` writes them." + reportNote + allowNote
                    + onlyWhenAsked,
                inputSchema: saveSchema(inScratch: inScratch)
            ),
            MCPTool(
                name: automationList,
                description: "List \(whose): each one's folder, name, schedule, tools, its last run, and whether it "
                    + "is ready, waits for the user's Allow or is broken.",
                inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]
            ),
            MCPTool(
                name: automationRun,
                description: "Run an automation now, whatever its schedule. It refuses while the automation waits for "
                    + "the user's Allow. It starts the run and answers at once: read how it went with "
                    + "automation_result; its result also goes to the Inbox the usual way. Use when the user asks you "
                    + "to run or try it.",
                inputSchema: [
                    "type": "object",
                    "properties": ["automation": automationProperty],
                    "required": ["automation"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: automationResult,
                description: "Read how an automation's last run went: status, when, what it reported with the points "
                    + "of its plan, why it failed, and the tools it was refused; and whether a run is under way. "
                    + "With `run` it reads that run instead, under `run` rather than `last_run`.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "automation": automationProperty,
                        "run": [
                            "type": "string",
                            "description": "A run's id, as automation_runs shows it. Omit for the last run.",
                        ],
                    ],
                    "required": ["automation"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: automationRuns,
                description: "List an automation's past runs, newest first, to compare them: each one's id, status, "
                    + "when it started and finished, its summary, why it failed and how many points its plan has. "
                    + "Read a whole run with automation_result and its `run`.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "automation": automationProperty,
                        "limit": [
                            "type": "integer",
                            "minimum": 1,
                            "maximum": .number(Double(mostRunsListed)),
                            "description": .string("How many of the newest runs to list; \(runsListed) by default."),
                        ],
                    ],
                    "required": ["automation"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: connectionSave,
                description: "Propose a connection for automations: an MCP server, an SSH host or a named secret. "
                    + "Connections are shared by every project, but for a folder the user bound to one project, so it "
                    + "is only a proposal: it is saved in a file on "
                    + "this Mac and neither its new nor its old version changes anything until the user clicks Allow "
                    + "in Settings › Connections. A secret's value never goes through you, the agent: write "
                    + "${NAME} in its place and ask the user to set the value there; anything else in `env` or "
                    + "`headers`, and what reads as a secret in `args` or `server.url`, is refused. A secret belongs "
                    + "to its connection, so a ${NAME} here does not read a separate secret of that name. To rename "
                    + "one, keep `name` and give `new_name`: its values, its Allow and the automations that use it "
                    + "follow, and neither it nor `folder`, which moves it into a folder of the page, needs Allow; "
                    + "another `name` makes a second connection. A connection in a folder is named <folder>.<name>, "
                    + "as connection_list shows it, and so are its tools. Use only when the user asks you to connect "
                    + "or rename something.",
                inputSchema: connectionSchema
            ),
            MCPTool(
                name: connectionList,
                description: "List the connections automations can use, in the order of the user's list in Settings › "
                    + "Connections; a folder the user bound to another project than yours is not there for you, the "
                    + "agent. For each: name, kind, where it points, whether it waits "
                    + "for the user's Allow, the names of its secrets and whether each has a value; `folder` is the "
                    + "folder it is in, if any, and then its name is <folder>.<name>. `tools` lists what "
                    + "it last offered and is there only for a connection checked since Drakkar started; this call "
                    + "starts no check, so without `tools` ask the user to open the connection in Settings › "
                    + "Connections. An automation turns a tool on as `<connection>.<tool>`, such as "
                    + "primrose.landing.exec for landing in the folder primrose. It shows no value, and "
                    + "neither arguments nor headers, which can hold one.",
                inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]
            ),
            MCPTool(
                name: connectionDelete,
                description: "Delete a connection no automation uses; the user can undo it for a while, and its "
                    + "secrets' values go after that. One that an automation uses is refused with their names: "
                    + "the user deletes it in Settings › Connections. Use only when the user asks you to.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "name": [
                            "type": "string",
                            "description": "The connection's name, <folder>.<name> for one in a folder.",
                        ]
                    ],
                    "required": ["name"],
                    "additionalProperties": false,
                ]
            ),
        ]
    }

    private static func saveSchema(inScratch: Bool) -> JSONValue {
        let path: JSONValue = ["type": "string", "description": "A path inside the automation's folder."]
        let scriptPath = "A script's path inside the automation's folder, not in data/."
        let scriptGets =
            "It gets LAST_RUN, the previous run's time, and DRAKKAR_DATA, the data folder, as env; `ssh <connection>` "
            + "works for an SSH connection turned on or named in secret_from."
        var properties: [String: JSONValue] = [
            "automation": [
                "type": "string",
                "description": "The folder or name of the automation to change. Omit to create one.",
            ],
            "name": ["type": "string", "description": "Its name; required for a new automation."],
            "prompt": [
                "type": "string",
                "description": "What the agent of a run is told, the text of PROMPT.md; required for a new automation.",
            ],
            "when": [
                "type": "object",
                "description": .string(
                    "When it runs: {\"kind\": \"manual\"} (a new automation's default), \"10min\", \"hour\", "
                        + "{\"kind\": \"day\", \"time\": \"08:00\"}, \"weekdays\" or \"mondays\" with a time, or "
                        + "{\"kind\": \"custom\", \"cron\": \"0 8 * * 1\"}. The user ticks it to put it on schedule."
                ),
            ],
            "missed_within_hours": [
                "type": "integer",
                "minimum": 1,
                "description": "How long after a firing the Mac was asleep for it may still run.",
            ],
            "run_first": [
                "type": ["string", "null"],
                "description": .string(
                    "\(scriptPath) It runs before the agent, which gets what it prints; if it prints nothing, the "
                        + "agent does not start. \(scriptGets)"
                ),
            ],
            "run_after": [
                "type": ["string", "null"],
                "description": .string(
                    "\(scriptPath) It runs after the agent and gets the result as the file in DRAKKAR_RESULT. "
                        + scriptGets
                ),
            ],
            "secret_from": [
                "type": ["string", "null"],
                "description": .string(
                    "The connection whose secrets run_first and run_after get as env, by name. A plain secret in a "
                        + "folder comes with the folder in front, PRIMROSE_API_KEY for primrose.API_KEY. Print only "
                        + "the data you need: Drakkar hides a value printed exactly, not an encoded one or one written "
                        + "to data/."
                ),
            ],
            "show_in_inbox": [
                "type": "string",
                "enum": .array(AutomationInboxRule.allCases.map { .string($0.rawValue) }),
            ],
            "model": ["type": ["string", "null"], "description": "The model's name; null for the agent's default."],
            "tools": [
                "type": "array",
                "items": ["type": "string"],
                "description": .string(
                    "The whole list of tools it gets besides reading files and writing its data folder: bash for "
                        + "any command on this Mac, bash(<command>) for one command with any arguments, such as "
                        + "bash(git log), each one a name of its own and never with bash; web-search; web-fetch; "
                        + "subagents, which get the same tools; <connection>.<tool>, such as logs.search, or "
                        + "primrose.logs.search for a connection in the folder primrose. "
                        + "Commands write only in data/ and temporary folders, and plain ssh, scp, rsync or git over "
                        + "ssh fail in them: reach a host through an SSH connection's tool, <connection>.exec. "
                        + "connection_list shows what connections offer, once they were checked."
                ),
            ],
            "files": [
                "type": "array",
                "description": "Files to write in its folder, such as skills/read-logs/SKILL.md; none in data/.",
                "items": [
                    "type": "object",
                    "properties": [
                        "path": path,
                        "text": ["type": "string", "description": "The file's whole text."],
                        "executable": ["type": "boolean", "description": "Needed for a script that runs by itself."],
                    ],
                    "required": ["path", "text"],
                    "additionalProperties": false,
                ],
            ],
            "delete_files": ["type": "array", "items": path, "description": "Files of its folder to delete."],
        ]
        if inScratch {
            properties[projectKey] = [
                "type": ["string", "null"],
                "description": .string(
                    "The project it works with: its name on Drakkar's list or its folder. A new automation without "
                        + "it has no project; null takes the project away."
                ),
            ]
        }
        return ["type": "object", "properties": .object(properties), "additionalProperties": false]
    }

    private static let connectionSchema: JSONValue = [
        "type": "object",
        "properties": [
            "name": [
                "type": "string",
                "description": .string(
                    "Its name: letters, digits, - and _, the prefix of its tools; <folder>.<name> for one in a "
                        + "folder, unique within it. A plain secret's name is its env name, outside folders. An "
                        + "existing name proposes a change to that connection."
                ),
            ],
            newNameKey: [
                "type": "string",
                "description": .string(
                    "Renames the existing connection `name` to this whole name: another folder in it moves the "
                        + "connection there. Other fields along with it propose a change to the renamed connection, "
                        + "which waits for Allow."
                ),
            ],
            "kind": [
                "type": "string",
                "enum": ["mcp", "ssh", "secret"],
                "description": "Needed unless the call only renames.",
            ],
            "server": [
                "type": "object",
                "description": .string(
                    "For mcp, as a server's README shows it, without the mcpServers wrapper: command, args, env; or "
                        + "url, headers. Values in env and headers are ${NAME}, as in \"Bearer ${TRACKER_KEY}\"."
                ),
            ],
            "host": ["type": "string", "description": "For ssh."],
            "port": ["type": "integer", "description": "For ssh; 22 by default."],
            "user": ["type": "string", "description": "For ssh."],
            "key_file": [
                "type": "string",
                "description": .string(
                    "For ssh: the private key's path on this Mac, such as ~/.ssh/deploy_ed25519. Without it the user "
                        + "pastes a key in Settings › Connections. You, the agent, never read the key."
                ),
            ],
            folderKey: [
                "type": "string",
                "description": .string(
                    "The folder of Settings › Connections to move it into, made when there is none of that name, "
                        + "which it takes into its name; an empty string takes it out of its folder. Without it the "
                        + "connection stays where it is."
                ),
            ],
        ],
        "required": ["name"],
        "additionalProperties": false,
    ]
}
