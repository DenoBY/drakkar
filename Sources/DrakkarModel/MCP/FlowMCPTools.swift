#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The flow tools of Drakkar's MCP server: read and change the flows that set how agents work.
///
/// The caller is the agent of a Drakkar pane, whichever agent it is; "its" flow is the own flow of that
/// pane's project, which Drakkar adds to the default flow, the only one an agent of a project reaches
/// (``FlowToolAnswers``). The wording names no agent, so every agent Drakkar runs can share the tools.
/// Every changing tool says to use it only when the user asks, so an agent does not rewrite its own
/// rules on a whim. Lines that run something wait for the user's Allow in Drakkar after any save
/// made here; nothing here touches git or files outside the flows.
package enum FlowMCPTools {
    package static let flowsList = "flows_list"
    package static let flowGet = "flow_get"
    package static let flowLineSave = "flow_line_save"
    package static let flowLineDelete = "flow_line_delete"
    package static let flowSave = "flow_save"
    package static let flowSetSave = "flow_set_save"

    /// Every flow tool name.
    ///
    /// None moves a project onto a flow there is or picks the default flow: an agent nudged by a
    /// repository must not move a project onto a flow whose commands are already allowed, so only the
    /// user does that, in Settings › Flows. A flow an agent creates is empty, and becomes its
    /// project's own only while the project has none.
    package static let names: Set<String> = [flowsList, flowGet, flowLineSave, flowLineDelete, flowSave, flowSetSave]

    /// The keys of a line's file header besides `kind`, `title` and `enabled`, as `flow_line_save`
    /// takes them.
    package static let lineFieldKeys = [
        "when", "name", "call-it-for", "model", "access", "role", "timing", "tools", "action", "condition",
        "event", "matcher", "time-limit", "block", "set", "about",
    ]

    private static let onlyWhenAsked =
        " Use only when the user explicitly asks to change how you, the agent, work in this project, or a "
        + "Drakkar flow."
    private static let allowNote =
        " A line that runs a command or a hook (role-done, message-command, a tool-check or finish-check "
        + "with action command, raw-hook, a skill whose text runs !`command`) is saved but waits for the "
        + "user's Allow in Drakkar before it runs; so does such a line you make work again: turned on, or "
        + "taken out of a set that is off."
    private static let setsNote =
        " A set groups lines that work together; a line in a set works only while the set is on."

    /// Returns the tool definitions for `tools/list`.
    ///
    /// - Parameters:
    ///   - agent: The caller's agent, whose tool names the examples use.
    ///   - inScratch: Whether the caller is the agent of Scratch: it has no project, so it names the flow.
    /// - Returns: The definitions.
    package static func definitions(for agent: AgentKind, inScratch: Bool = false) -> [MCPTool] {
        let project = projectDefinitions(dialect: agent.definition?.flowDialect)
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
        "List the Drakkar flows: named lists of rules, skills, roles and checks that set how you, the agent, work in "
        + "a project. Shows which flow is the default (run by every project, a project's own flow added to it), the "
        + "projects that chose each, and each flow's sets. Only the user changes which flow a project has, in "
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

    /// The tools of a check as `dialect` names them, as an example after `tools`; none for an agent without flows.
    private static func toolsExample(_ dialect: (any FlowDialect)?) -> String {
        guard let dialect else { return "" }
        return " such as `\(dialect.fileEditTools)` or `\(dialect.shellTool): git commit*`"
    }

    private static func projectDefinitions(dialect: (any FlowDialect)?) -> [MCPTool] {
        [
            MCPTool(
                name: flowsList,
                description: "List this project's own Drakkar flow, with its sets: a named list of rules, skills, "
                    + "roles and checks that Drakkar adds to the default flow every project runs, to set how you, the "
                    + "agent, work here. Empty while the project has none; `shared` tells whether other projects "
                    + "have it too. The default flow, and which flow a project has, only the user changes, in "
                    + "Settings › Flows.",
                inputSchema: ["type": "object", "properties": [:]]
            ),
            MCPTool(
                name: flowGet,
                description: "Show a Drakkar flow with its sets and every line: kind, title, whether it is on "
                    + "(`enabled`, its own switch), its set, its fields and text, whether it waits for the user's "
                    + "Allow, and `active`: whether it works now (on, its set on, its role on for role-done, not "
                    + "waiting for Allow). Without `flow`, this project's own flow; you, the agent, reach no other."
                    + setsNote,
                inputSchema: [
                    "type": "object",
                    "properties": ["flow": flowProperty],
                ]
            ),
            MCPTool(
                name: flowLineSave,
                description: "Create or update one line of a Drakkar flow. The fields mirror the line's file. "
                    + "Kinds: rule (always followed; text), rule-when-fits (when; text), skill (when, name; "
                    + "text = SKILL.md body; a skill is a folder and this edits only its SKILL.md, it can't add "
                    + "or change the files next to it), role (subagent: call-it-for, model, access; text = instructions), "
                    + "role-done (role; text = command run when that role finishes), message-command (text = "
                    + "command run on each user message), tool-check (timing before|after|after-failure, tools"
                    + toolsExample(dialect) + ", action command|reminder, block; text), "
                    + "finish-check (condition always|files-changed, action command|reminder|hand-to, role for "
                    + "hand-to, block; text), raw-hook (event, matcher; text = hook handler JSON). `set`: the id of a set of the "
                    + "flow to put the line in, \"\" to take it out; role-done has no set of its own, it is in its "
                    + "role's set. `about`: one line on what the line does, shown under its name; required "
                    + "when the line runs a command or a check (role-done, message-command, tool-check, "
                    + "finish-check, raw-hook), \"\" to clear it. Updating a line changes only the fields given; "
                    + "a new kind keeps the title, switch, set and about." + setsNote + allowNote + onlyWhenAsked,
                inputSchema: lineSchema
            ),
            MCPTool(
                name: flowLineDelete,
                description: "Delete one line of a Drakkar flow; the user can undo it." + onlyWhenAsked,
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "flow": flowProperty,
                        "id": ["type": "string", "description": "The line's id, as flow_get shows it."],
                    ],
                    "required": ["id"],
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
                name: flowSetSave,
                description: "Create or change a set of a Drakkar flow: lines that work together and are turned on "
                    + "and off together, such as a skill with the checks it needs. A new set is on and empty; put "
                    + "lines in it with flow_line_save `set`. You can rename a set, change its about, or turn it "
                    + "off; only the user turns a set on, in Settings › Flows. A line that runs a command and "
                    + "starts working by your change waits for the user's Allow." + onlyWhenAsked,
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "flow": flowProperty,
                        "set": [
                            "type": "string",
                            "description": .string(
                                "The set's id, as flow_get shows it. Omit to create a set; its id comes from the name."
                            ),
                        ],
                        "name": ["type": "string", "description": "The set's name; required for a new set."],
                        "about": ["type": "string", "description": "What the set is for, in a sentence or two."],
                        "enabled": [
                            "type": "boolean",
                            "description": "false turns the set off; only the user turns it on.",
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

    private static var lineSchema: JSONValue {
        var properties: [String: JSONValue] = [
            "flow": flowProperty,
            "id": [
                "type": "string",
                "description":
                    "The line to update, as flow_get shows it. Omit to add a line; its id comes from the title.",
            ],
            "kind": [
                "type": "string",
                "enum": [
                    "rule", "rule-when-fits", "skill", "role", "role-done", "message-command", "tool-check",
                    "finish-check", "raw-hook",
                ],
                "description": "Required for a new line.",
            ],
            "title": ["type": "string", "description": "Short name shown in Drakkar, such as `Run swift test`."],
            "enabled": ["type": "boolean"],
            "text": ["type": "string", "description": "The text below the line's header; see the kinds."],
            "model": ["type": "string", "enum": ["same-as-main", "opus", "sonnet", "haiku"]],
            "access": ["type": "string", "enum": ["read-only", "can-edit"]],
            "timing": ["type": "string", "enum": ["before", "after", "after-failure"]],
            "action": ["type": "string", "enum": ["command", "reminder", "hand-to"]],
            "condition": ["type": "string", "enum": ["always", "files-changed"]],
            "time-limit": ["type": "integer", "minimum": 1, "maximum": 3600, "description": "Seconds."],
            "block": [
                "type": "string",
                "enum": ["always", "once"],
                "description": .string(
                    "How often a failing command of a tool-check or finish-check stops you, the agent: `once` "
                        + "lets the same objections through when you try again. Default always."
                ),
            ],
        ]
        for key in ["when", "name", "call-it-for", "role", "tools", "event", "matcher"] {
            properties[key] = ["type": "string"]
        }
        properties["set"] = [
            "type": "string",
            "description": "The id of a set of the flow, as flow_get shows it; \"\" for none.",
        ]
        properties["about"] = [
            "type": "string",
            "description": .string(
                "One line on what the line does, shown under its name. Required when the line runs a command "
                    + "or a check: role-done, message-command, tool-check, finish-check, raw-hook."
            ),
        ]
        return ["type": "object", "properties": .object(properties), "additionalProperties": false]
    }
}
