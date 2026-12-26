package enum CodexPermissionMode: String, Sendable, CaseIterable {
    case manual
    case ownSettings
    case askOutsideFolder
    case fullAccess

    package init(_ id: AgentPermissionMode.Name) {
        self = Self(rawValue: id.rawValue) ?? .manual
    }

    package var id: AgentPermissionMode.Name { AgentPermissionMode.Name(rawValue: rawValue) }

    package var mode: AgentPermissionMode {
        switch self {
        case .manual:
            AgentPermissionMode(
                id: id,
                label: "Manual",
                explanation: "Asks before edits. A command only reads, unless Codex asks to run it outside the sandbox."
            )
        case .ownSettings:
            AgentPermissionMode(
                id: id,
                label: "Own settings",
                explanation: "As codex starts in your terminal: ~/.codex/config.toml. A resumed session keeps "
                    + "the permissions it had."
            )
        case .askOutsideFolder:
            AgentPermissionMode(
                id: id,
                label: "Ask outside folder",
                explanation: "Edits and runs commands in its folder; asks before anything outside it."
            )
        case .fullAccess:
            AgentPermissionMode(
                id: id,
                label: "Full access",
                explanation: "Skips prompts and the sandbox. Use only in an isolated environment.",
                isUnsafe: true
            )
        }
    }

    package var serverOptions: [String] {
        switch self {
        case .manual: Self.options(sandbox: "read-only", approval: "on-request")
        case .ownSettings: []
        case .askOutsideFolder: Self.options(sandbox: "workspace-write", approval: "on-request")
        case .fullAccess: Self.options(sandbox: "danger-full-access", approval: "never")
        }
    }

    private static func options(sandbox: String, approval: String) -> [String] {
        CodexConfig.option("sandbox_mode", CodexConfig.text(sandbox))
            + CodexConfig.option("approval_policy", CodexConfig.text(approval))
    }
}
