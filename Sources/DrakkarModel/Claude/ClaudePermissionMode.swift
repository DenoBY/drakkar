package enum ClaudePermissionMode: String, Sendable, CaseIterable {
    case manual
    case acceptEdits
    case auto
    case dontAsk
    case plan
    case bypassPermissions

    package init(_ id: AgentPermissionMode.Name) {
        self = Self(rawValue: id.rawValue) ?? .manual
    }

    package var id: AgentPermissionMode.Name { AgentPermissionMode.Name(rawValue: rawValue) }

    /// The value of `claude --permission-mode`; `default`, the older name of `manual`, every version accepts.
    package var argument: String { self == .manual ? "default" : rawValue }

    package var mode: AgentPermissionMode {
        switch self {
        case .manual:
            AgentPermissionMode(id: id, label: "Manual", explanation: "Asks before edits and commands.")
        case .acceptEdits:
            AgentPermissionMode(
                id: id,
                label: "Accept edits",
                explanation:
                    "Edits files and runs common file commands without asking; asks before other commands."
            )
        case .auto:
            AgentPermissionMode(
                id: id,
                label: "Auto",
                explanation:
                    "A safety check reviews each action and blocks risky ones. Needs a supported model and plan."
            )
        case .dontAsk:
            AgentPermissionMode(
                id: id,
                label: "Don't ask",
                explanation: "Never asks. Anything not already allowed is refused."
            )
        case .plan:
            AgentPermissionMode(
                id: id,
                label: "Plan",
                explanation: "Reads and proposes changes; edits nothing until you approve."
            )
        case .bypassPermissions:
            AgentPermissionMode(
                id: id,
                label: "Bypass permissions",
                explanation: "Skips prompts and safety checks. Use only in an isolated environment.",
                isUnsafe: true
            )
        }
    }
}
