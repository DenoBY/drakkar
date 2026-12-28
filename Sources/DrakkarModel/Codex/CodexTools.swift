package enum CodexTools {
    package static let shell = "Bash"
    package static let patch = "apply_patch"
    /// Its question stays in the window while the turn ends; `request_user_input` keeps the thread waiting instead.
    package static let questionPastTurn = "request_user_input_async"

    private static let titles = [
        patch: "Edit",
        "update_plan": "Update plan",
        "view_image": "View image",
        "web_search": "Web search",
        "request_user_input": "Question",
        questionPastTurn: "Question",
        "spawn_agent": "Start subagent",
        "send_input": "Message subagent",
        "send_message": "Message subagent",
        "resume_agent": "Resume subagent",
        "wait": "Wait for subagents",
        "wait_agent": "Wait for subagents",
        "close_agent": "Close subagent",
    ]

    static func title(_ name: String) -> String? {
        titles[name.hasPrefix(agentsPrefix) ? String(name.dropFirst(agentsPrefix.count)) : name]
    }

    package static func shownTitle(_ name: String) -> String { title(name) ?? MCPToolName.titleOrName(of: name) }

    package static func editTitle(ofChange kind: String?) -> String {
        switch kind {
        case "add": "Write"
        case "delete": "Delete"
        default: "Update"
        }
    }

    /// Codex puts the version of its subagents in front of their tools, as in `multi_agent_v1wait_agent`.
    private static let agentsPrefix = "multi_agent_v1"

    /// The hooks' name of a subagents' tool that a conversation tells in camel case, as in `spawnAgent`.
    static func hookName(ofCollaboration tool: String) -> String {
        tool.reduce(into: "") { name, character in
            name += character.isUppercase ? "_\(character.lowercased())" : String(character)
        }
    }
}
