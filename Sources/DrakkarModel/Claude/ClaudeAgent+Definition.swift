#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension ClaudeAgent {
    /// `claude` in shells, run through the shim of the host's `ClaudeShim`.
    ///
    /// A Drakkar started from a `claude` pane inherits that pane's id, and one started from a Claude Code
    /// session its marker: the shim would take every run for a nested one and skip the hooks.
    package static let shellCommand = ShellCommand(
        name: "claude",
        agent: .claude,
        emptiedVariables: [DrakkarEnvironment.agentID, ClaudeCommandLine.insideClaude],
        flowPluginsVariable: ShellVariables.flowPlugins
    )

    package var kind: AgentKind { .claude }
    package var displayName: String { "Claude" }
    package var productName: String { "Claude Code" }
    package var maker: String { "Anthropic" }
    package var mark: String { "✻" }
    package var installGuide: URL? { URL(string: "https://docs.claude.com/en/docs/claude-code/setup") }
    package var signInCommand: String { "claude /login" }
    package var asksToSignIn: Bool { true }
    package var tellsCost: Bool { true }
    package var tellsContext: Bool { true }
    package var takesTypedText: Bool { true }
    package var minimumVersion: AgentVersion? { nil }
    package var updateCommand: String { "claude update" }
    package var abilities: Set<AgentAbility> { Set(AgentAbility.allCases) }
    package var instructionFiles: String { "CLAUDE.md, skills, agents and commands" }
    package var profile: AgentProfile { Self.profile }
    package var sessionVariables: SessionVariables { Self.sessionVariables }
    package var flowDialect: (any FlowDialect)? { ClaudeFlowDialect() }
    package var timings: AgentTimings { .claude }
    package var permissionModes: [AgentPermissionMode] { ClaudePermissionMode.allCases.map(\.mode) }
    package var models: [AgentModel] {
        [
            AgentModel(id: "opus", label: "Opus"), AgentModel(id: "sonnet", label: "Sonnet"),
            AgentModel(id: "haiku", label: "Haiku"),
        ]
    }
    package var newAutomationModel: String? { "sonnet" }
    package var automationTools: [AutomationToolName] { [.anyCommand, .webSearch, .webFetch, .subagents] }
    package var automationCommandNotes: AutomationCommandNotes {
        AutomationCommandNotes(
            any: "Runs any command; it reads only this automation's folder and the project, and writes only to data/.",
            only: "Read-only commands like ls, cat and grep also run, only inside this automation’s folders and its "
                + "project."
        )
    }
    package var proxyProbe: AgentProxyProbe { .claude }
    package var shellCommand: ShellCommand? { Self.shellCommand }
    package var sessionMessageTool: String? { "SendMessage" }

    package func usage(statusLine body: Data) throws -> AgentUsage {
        try ClaudeStatusLineInput.usage(json: body)
    }

    package func readableHeadlessLines(of line: Data, servers: Set<String>) -> [RunOutputLine] {
        ClaudeStreamParser.readableLines(of: line, servers: servers)
    }

    package func ownsVariable(_ name: String) -> Bool {
        ClaudeHeadlessEnvironment.isOwn(name)
    }

    package func headlessFailureExplanation(of code: String) -> RunFailureExplanation? {
        ClaudeFailureExplanation.of(code)
    }
}
