import Foundation

/// The flow tools of Drakkar's MCP server: read and change the flows that set how agents work.
///
/// The caller is the agent of a Drakkar pane, whichever agent it is; "its" flow is the flow of that
/// pane's project. The wording names no agent, so every agent Drakkar runs can share the tools.
/// Every changing tool says to use it only when the user asks, so an agent does not rewrite its own
/// rules on a whim. Lines that run something wait for the user's Allow in Drakkar after any save
/// made here; nothing here touches git or files outside the flows.
package enum FlowMCPTools {
    package static let flowsList = "flows_list"
    package static let flowGet = "flow_get"
    package static let flowLineSave = "flow_line_save"
    package static let flowLineDelete = "flow_line_delete"
    package static let flowSave = "flow_save"
    package static let flowSetDefault = "flow_set_default"
    package static let projectFlowSet = "project_flow_set"

    /// Every flow tool name.
    package static let names: Set<String> = [
        flowsList, flowGet, flowLineSave, flowLineDelete, flowSave, flowSetDefault, projectFlowSet,
    ]

    /// The keys of a line's file header besides `kind`, `title` and `enabled`, as `flow_line_save`
    /// takes them.
    package static let lineFieldKeys = [
        "when", "name", "call-it-for", "model", "access", "role", "timing", "tools", "action", "condition",
        "event", "matcher", "time-limit",
    ]

    private static let onlyWhenAsked =
        " Use only when the user explicitly asks to change how you, the agent, work in this project, or a "
        + "Drakkar flow."
    private static let allowNote =
        " A line that runs a command or a hook (role-done, message-command, a tool-check or finish-check "
        + "with action command, raw-hook) is saved but waits for the user's Allow in Drakkar before it runs."

    /// Returns the tool definitions for `tools/list`.
    package static func definitions() -> [MCPTool] {
        [
            MCPTool(
                name: flowsList,
                description: "List the Drakkar flows: named sets of rules, skills, roles and checks that set how "
                    + "you, the agent, work in a project. Shows which flow is the default (used by every project that "
                    + "chose none), which one this project uses, and the projects that chose each.",
                inputSchema: ["type": "object", "properties": [:]]
            ),
            MCPTool(
                name: flowGet,
                description: "Show a Drakkar flow with every line: kind, title, whether it is on, its fields and "
                    + "text, and whether it waits for the user's Allow. Without `flow`, this project's flow.",
                inputSchema: [
                    "type": "object",
                    "properties": ["flow": flowProperty],
                ]
            ),
            MCPTool(
                name: flowLineSave,
                description: "Create or update one line of a Drakkar flow. The fields mirror the line's file. "
                    + "Kinds: rule (always followed; text), rule-when-fits (when; text), skill (when, name; "
                    + "text = SKILL.md body), role (subagent: call-it-for, model, access; text = instructions), "
                    + "role-done (role; text = command run when that role finishes), message-command (text = "
                    + "command run on each user message), tool-check (timing before|after|after-failure, tools "
                    + "such as `Edit, Write` or `Bash: git commit*`, action command|reminder; text), finish-check "
                    + "(condition always|files-changed, action command|reminder|hand-to, role for hand-to; "
                    + "text), raw-hook (event, matcher; text = hook handler JSON). Updating a line changes only "
                    + "the fields given." + allowNote + onlyWhenAsked,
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
                description: "Create, rename or duplicate a Drakkar flow. A new flow is empty; a duplicate copies "
                    + "every line. Neither is used by a project until project_flow_set or flow_set_default."
                    + onlyWhenAsked,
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
                name: flowSetDefault,
                description: "Make a Drakkar flow the default: every project that names no flow of its own uses it."
                    + onlyWhenAsked,
                inputSchema: [
                    "type": "object",
                    "properties": ["flow": ["type": "string", "description": "The flow's id or name."]],
                    "required": ["flow"],
                ]
            ),
            MCPTool(
                name: projectFlowSet,
                description: "Choose the Drakkar flow this project uses; agent sessions started afterwards follow "
                    + "it. Pass `default` to go back to the default flow." + onlyWhenAsked,
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "flow": ["type": "string", "description": "The flow's id or name, or `default`."]
                    ],
                    "required": ["flow"],
                ]
            ),
        ]
    }

    private static let flowProperty: LSPAny = [
        "type": "string",
        "description": "The flow's id or name. Omit for this project's flow.",
    ]

    private static var lineSchema: LSPAny {
        var properties: [String: LSPAny] = [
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
        ]
        for key in ["when", "name", "call-it-for", "role", "tools", "event", "matcher"] {
            properties[key] = ["type": "string"]
        }
        return ["type": "object", "properties": .object(properties), "additionalProperties": false]
    }
}
