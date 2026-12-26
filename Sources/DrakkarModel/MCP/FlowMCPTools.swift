#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The flow tools of Drakkar's MCP server: read and change the flows that set how agents work, by the files they are.
///
/// The caller is the agent of a Drakkar pane, whichever agent it is; "its" flow is the own flow of that
/// pane's project, which Drakkar adds to the default flow, the only one an agent of a project reaches
/// (``FlowToolAnswers``). The wording names no agent but the folder each has, so every agent Drakkar runs can share the
/// tools. Every changing tool says to use it only when the user asks, so an agent does not rewrite its own
/// rules on a whim, and every change of a line made here waits for the user's Allow in Drakkar; nothing here
/// touches git or files outside the flows.
package enum FlowMCPTools {
    package static let flowsList = "flows_list"
    package static let flowGet = "flow_get"
    package static let flowFileSave = "flow_file_save"
    package static let flowFileDelete = "flow_file_delete"
    package static let flowSave = "flow_save"
    package static let flowGroupSave = "flow_group_save"

    /// Every flow tool name.
    ///
    /// None moves a project onto a flow there is or picks the default flow: an agent nudged by a
    /// repository must not move a project onto a flow whose commands are already allowed, so only the
    /// user does that, in Settings › Flows. A flow an agent creates is empty, and becomes its
    /// project's own only while the project has none.
    package static let names: Set<String> = Set(
        [flowsList, flowGet, flowFileSave, flowFileDelete, flowSave, flowGroupSave] + replaced.keys
    )

    /// The tools of the release before this one, which only answer what took their place.
    ///
    /// Remove them in the next release.
    package static let replaced = [
        "flow_line_save": flowFileSave, "flow_line_delete": flowFileDelete, "flow_set_save": flowGroupSave,
    ]

    /// The answer of ``replaced`` tools.
    package static func replacedBy(_ tool: String) -> String {
        "This tool is gone: a flow is a folder of files now. Use \(tool); flow_get shows the files."
    }

    private static let onlyWhenAsked =
        " Use only when the user explicitly asks to change how you, the agent, work in this project, or a "
        + "Drakkar flow."
    private static let allowNote =
        " Every change waits for the user's Allow in Drakkar: a new line does not work until then, and a line "
        + "you change works as it was. A session keeps the hooks, skills and agents it started with."
    private static let groupsNote =
        " A group holds lines that work together; a line in a group works only while the group is on."

    /// Returns the tool definitions for `tools/list`.
    ///
    /// - Parameters:
    ///   - agent: The caller's agent, whose folder the examples use.
    ///   - inScratch: Whether the caller is the agent of Scratch: it has no project, so it names the flow.
    /// - Returns: The definitions.
    package static func definitions(for agent: AgentKind, inScratch: Bool = false) -> [MCPTool] {
        let project = projectDefinitions(agent)
        guard inScratch else { return project }
        return project.map { tool in
            var tool = tool
            switch tool.name {
            case flowsList: tool.description = scratchList
            case flowSave: tool.description = scratchSave
            default:
                tool.description = tool.description.replacing(
                    "Without `flow`, this project's own flow; you, the agent, reach no other.",
                    with: "You, the agent, are in Scratch, with no project of your own: name the flow."
                )
            }
            tool.inputSchema = namingFlow(tool.inputSchema)
            return tool
        }
    }

    /// `flows_list` for the agent of Scratch, which reaches every flow.
    private static let scratchList =
        "List the Drakkar flows: folders of rules, skills, subagents and hooks that set how you, the agent, work in "
        + "a project. Shows which flow is the default (run by every project, a project's own flow added to it), the "
        + "projects that chose each, and each flow's groups. Only the user changes which flow a project has, in "
        + "Settings › Flows. In Scratch no flow is this project's."

    /// `flow_save` for the agent of Scratch.
    private static let scratchSave =
        "Create, rename or duplicate a Drakkar flow. A new flow is empty; a duplicate copies every line. Neither is "
        + "used by a project until the user picks it in Settings › Flows." + onlyWhenAsked

    /// `schema`, whose `flow` argument, if any, says that the flow must be named.
    private static func namingFlow(_ schema: JSONValue) -> JSONValue {
        guard var object = schema.objectValue, var properties = object["properties"]?.objectValue,
            var flow = properties["flow"]?.objectValue
        else { return schema }
        flow["description"] = "The flow's id or name; flows_list shows them."
        properties["flow"] = .object(flow)
        object["properties"] = .object(properties)
        return .object(object)
    }

    private static func projectDefinitions(_ agent: AgentKind) -> [MCPTool] {
        [
            MCPTool(
                name: flowsList,
                description: "List this project's own Drakkar flow, with its groups: a folder of rules, skills, "
                    + "subagents and hooks that Drakkar adds to the default flow every project runs, to set how you, "
                    + "the agent, work here. Empty while the project has none; `shared` tells whether other projects "
                    + "have it too. The default flow, and which flow a project has, only the user changes, in "
                    + "Settings › Flows.",
                inputSchema: ["type": "object", "properties": [:]]
            ),
            MCPTool(
                name: flowGet,
                description:
                    "Show a Drakkar flow with its groups and every line: its path, name, about, group, whether "
                    + "it is on (`enabled`, its own switch), its files with their text, whether it waits for the user's "
                    + "Allow (`change_waiting_for_allow`: your change of a line that works), and `active`: whether it "
                    + "works in a new session (on, its group on, not waiting for Allow; `off_because` tells why a line "
                    + "was turned off as its flow became files). Without `flow`, this project's own flow; you, the "
                    + "agent, reach no other." + groupsNote,
                inputSchema: [
                    "type": "object",
                    "properties": ["flow": flowProperty],
                ]
            ),
            MCPTool(
                name: flowFileSave,
                description: fileSaveDescription(agent) + groupsNote + allowNote + onlyWhenAsked,
                inputSchema: fileSchema(agent)
            ),
            MCPTool(
                name: flowFileDelete,
                description: "Delete a line of a Drakkar flow, or one file next to it, once the user allows it; until "
                    + "then it works. The path of a line, or of the file that holds it (SKILL.md, hook.json), deletes "
                    + "the whole line." + onlyWhenAsked,
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "flow": flowProperty,
                        "path": ["type": "string", "description": "The path in the flow, as flow_get shows it."],
                    ],
                    "required": ["path"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: flowSave,
                description: "Create this project's own Drakkar flow, or rename or duplicate it. A new flow is empty "
                    + "and becomes this project's own at once, added to the default flow; a project has one, so "
                    + "create works only while it has none. A duplicate copies every line and is used by no project "
                    + "until the user picks it in Settings › Flows. A flow other projects have too only the user "
                    + "changes." + onlyWhenAsked,
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["create", "rename", "duplicate"]],
                        "flow": [
                            "type": "string",
                            "description": "The flow to rename or duplicate (id or name); not for create.",
                        ],
                        "name": ["type": "string", "description": "The new flow's name, or the new name."],
                    ],
                    "required": ["action", "name"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: flowGroupSave,
                description: "Create or change a group of a Drakkar flow: lines that work together and are turned on "
                    + "and off together, such as a skill with the hooks it needs. A new group is on and empty; put "
                    + "lines in it with flow_file_save `group`. You can rename a group or change its about; "
                    + "only the user turns a group on or off, in Settings › Flows." + onlyWhenAsked,
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "flow": flowProperty,
                        "group": [
                            "type": "string",
                            "description": .string(
                                "The group's id, as flow_get shows it. Omit to create a group; its id comes from the "
                                    + "name."
                            ),
                        ],
                        "name": ["type": "string", "description": "The group's name; required for a new group."],
                        "about": ["type": "string", "description": "What the group is for, in a sentence or two."],
                        "enabled": [
                            "type": "boolean",
                            "description": "Whether a new group is on; only the user turns a group on or off later.",
                        ],
                    ],
                    "additionalProperties": false,
                ]
            ),
        ]
    }

    private static let flowProperty: JSONValue = [
        "type": "string",
        "description": "The flow's id or name. Omit for this project's flow.",
    ]

    private static func fileSaveDescription(_ agent: AgentKind) -> String {
        let own = agent.rawValue
        let scripts = agent.definition?.flowDialect.map {
            "; put its scripts next to it and call them by `\"\($0.hookFolder("<name>"))/<file>\"`"
        }
        let subagent = FlowPlace(agent: agent, kind: .subagent, name: "<name>").path
        return "Create or change one file of a Drakkar flow, or only a line's name, about or group (then without "
            + "`text`). Places: `rules/<name>.md` (text every session gets, no header) and `skills/<name>/SKILL.md` (a "
            + "standard skill) for every agent; `\(own)/hooks/<name>/hook.json`, `\(subagent)`, "
            + "`\(own)/skills/<name>/SKILL.md` and `\(own)/rules/<name>.md` for \(agent.productName) only. Hooks and "
            + "subagents are written in the agent's own format, by its documentation: hook.json is a JSON object with "
            + "`hooks` as in the agent's settings\(scripts ?? "")"
            + "; a file that starts with `#!` is made executable. Drakkar "
            + "translates nothing from one agent to another: what two agents need is two files. Save the file that "
            + "makes the line first (SKILL.md, hook.json), then the files next to it."
    }

    private static func fileSchema(_ agent: AgentKind) -> JSONValue {
        [
            "type": "object",
            "properties": [
                "flow": flowProperty,
                "path": [
                    "type": "string",
                    "description": .string(
                        "The file's path in the flow, such as `rules/tone.md` or "
                            + "`\(agent.rawValue)/hooks/test-gate/check.sh`; names are kebab-case."
                    ),
                ],
                "text": [
                    "type": "string",
                    "description": "The whole text of the file. Required for a new file; omit to keep it.",
                ],
                "name": [
                    "type": "string",
                    "description": "The line's name in plain words, shown in Drakkar; required for new hooks.",
                ],
                "about": [
                    "type": "string",
                    "description": .string(
                        "One line on what the line does, in plain words, shown under its name; required for new "
                            + "hooks, \"\" to clear it."
                    ),
                ],
                "group": [
                    "type": "string",
                    "description": "The id of a group of the flow, as flow_get shows it; \"\" for none.",
                ],
                "enabled": ["type": "boolean", "description": "The line's own switch."],
            ],
            "required": ["path"],
            "additionalProperties": false,
        ]
    }
}
