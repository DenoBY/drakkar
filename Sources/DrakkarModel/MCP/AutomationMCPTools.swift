#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The automation and connection tools of Drakkar's MCP server: what an agent in a pane saves, lists and runs.
///
/// What an agent saves is written to Drakkar's folders on this Mac, not to a repository, and runs only after the
/// user's Allow in Settings; the agent cannot allow it. An agent of a project reaches the automations of that project;
/// the agent of Scratch reaches them all, with `project` naming where one belongs. An agent only proposes connections,
/// and calls through Drakkar (`connection_call`) those the user bound to its project, the agent of Scratch every one.
/// No tool takes a secret's value: settings name it as `${NAME}`.
package enum AutomationMCPTools {
    package static let automationSave = "automation_save"
    package static let automationList = "automation_list"
    package static let automationRun = "automation_run"
    package static let automationResult = "automation_result"
    package static let automationRuns = "automation_runs"
    package static let automationGuide = "automation_guide"
    package static let connectionSave = "connection_save"
    package static let connectionList = "connection_list"
    package static let connectionDelete = "connection_delete"
    package static let connectionCall = "connection_call"

    /// Every automation and connection tool name.
    package static let names = automationNames.union(connectionNames)

    /// The automation tools: each machine's engine answers its own automations.
    package static let automationNames: Set<String> = [
        automationSave, automationList, automationRun, automationResult, automationRuns, automationGuide,
    ]

    /// The connection tools: the Mac's window answers its agents' about the Mac's connections.
    package static let connectionNames: Set<String> = [
        connectionSave, connectionList, connectionDelete, connectionCall,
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
        "show_in_inbox", "agent", "model", "tools", "tasks_at_once", "files", "delete_files",
    ]

    /// The end of each automation tool's description.
    private static let readGuide = " Read \(automationGuide) first."

    private static let automationProperty: JSONValue = [
        "type": "string",
        "description": "The automation's folder or name, as automation_list shows it.",
    ]

    /// Returns the tool definitions for `tools/list`.
    ///
    /// - Parameters:
    ///   - inScratch: Whether the caller is the agent of Scratch, which has no project of its own.
    ///   - machine: The machine whose automations the agent reaches.
    /// - Returns: The definitions.
    package static func definitions(inScratch: Bool = false, on machine: AutomationToolMachine = .mac) -> [MCPTool] {
        automationDefinitions(inScratch: inScratch, on: machine)
            + connectionDefinitions(inScratch: inScratch, on: machine)
    }

    private static func automationDefinitions(inScratch: Bool, on machine: AutomationToolMachine) -> [MCPTool] {
        let whose = inScratch ? "all the automations of \(machine.name)" : "the automations of this project"
        return [
            MCPTool(
                name: automationSave,
                description: "Create or change a Drakkar automation, which waits for the user's Allow, one you change "
                    + "going on as it was; only when the user asks." + readGuide,
                inputSchema: saveSchema(inScratch: inScratch, on: machine)
            ),
            MCPTool(
                name: automationList,
                description: "List \(whose) with their settings, last run and whether each is ready, waits for Allow "
                    + "or is broken; `change_waiting_for_allow` is your change of one that works." + readGuide,
                inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]
            ),
            MCPTool(
                name: automationRun,
                description: "Run an allowed automation now, whatever its schedule, answering at once; only when the "
                    + "user asks." + readGuide,
                inputSchema: [
                    "type": "object",
                    "properties": ["automation": automationProperty],
                    "required": ["automation"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: automationResult,
                description: "Read how an automation's last run, or the one `run` names, went: status, result, tasks "
                    + "and refused tools." + readGuide,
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
                description: "List an automation's past runs, newest first, each with its id, status, times, summary "
                    + "and how many tasks it reported." + readGuide,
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
                name: automationGuide,
                description: "Read-only: Drakkar's guide to automations: the prompt, how a run reports problems and "
                    + "tasks, the schedule, tasks at once, Allow, and what \(automationResult) and \(automationRuns) "
                    + "give. Read it before saving or changing an automation.",
                inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]
            ),
        ]
    }

    private static func agents(on machine: AutomationToolMachine) -> [AgentKind] {
        AgentKind.offered(for: .automations, onServer: machine == .server)
    }

    /// Which of these tools each agent has: `claude has bash, web-search; codex has bash, network`.
    private static func ownTools(on machine: AutomationToolMachine) -> String {
        agents(on: machine).map { agent in
            let tools = agent.definition?.automationTools.map(\.name) ?? []
            return "\(agent.rawValue) has \(tools.joined(separator: ", "))"
        }.joined(separator: "; ")
    }

    private static func saveSchema(inScratch: Bool, on machine: AutomationToolMachine) -> JSONValue {
        let path: JSONValue = ["type": "string", "description": "A path inside the automation's folder."]
        let scriptPath = "A script's path inside the automation's folder, not in data/."
        let scriptGets =
            "It gets LAST_RUN, the previous run's time, and DRAKKAR_DATA, the data folder, as env; `ssh <connection>` "
            + "works for an SSH connection turned on; each plain secret turned on as secret(<connection>) is in its "
            + "env under its own name, as $DB_PASSWORD for primrose.DB_PASSWORD."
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
                "description": .string("How long after a firing \(machine.asleep) for it may still run."),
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
            "show_in_inbox": [
                "type": "string",
                "enum": .array(AutomationInboxRule.allCases.map { .string($0.rawValue) }),
            ],
            "agent": [
                "type": "string",
                "enum": .array(agents(on: machine).map { .string($0.rawValue) }),
                "description": .string(
                    "The agent of its runs; a new automation without it takes the user's main agent. With another "
                        + "agent the model goes back to the default unless you give one."
                ),
            ],
            "model": ["type": ["string", "null"], "description": "The model's name; null for the agent's default."],
            "tools": [
                "type": "array",
                "items": ["type": "string"],
                "description": .string(
                    "The whole list of tools it gets besides reading files and writing its data folder: bash for "
                        + "any command on \(machine.name), bash(<command>) for one command with any arguments, such as "
                        + "bash(git log), each one a name of its own and never with bash; "
                        + "network, for commands that reach the network; web-search; web-fetch; subagents, which get "
                        + "the same tools (\(ownTools(on: machine))); <connection>.<tool>, such as logs.search, or "
                        + "primrose.logs.search for a connection in the folder primrose, which the agent calls through "
                        + "Drakkar with connection_call; secret(<connection>) for a plain secret in the env of the agent "
                        + "and of run_first and run_after, such as secret(primrose.DB_PASSWORD). An automation of a "
                        + "project turns on only connections the user bound to that project; one of no project, any. "
                        + "Commands write only in data/ and temporary folders, and plain ssh, scp, rsync or git over "
                        + "ssh fail in them: reach a host through an SSH connection's tools, <connection>.exec for a "
                        + "command, <connection>.download and <connection>.upload for a file. "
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
            "tasks_at_once": [
                "type": "integer",
                "minimum": .number(Double(Automation.tasksAtOnceRange.lowerBound)),
                "maximum": .number(Double(Automation.tasksAtOnceRange.upperBound)),
                "description": .string(
                    "How many of the tasks its runs start run at once; \(Automation.defaultTasksAtOnce) by default."
                ),
            ],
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
}
