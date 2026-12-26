#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// OpenAI's Codex CLI, on the Mac and on a server's host alike.
package struct CodexAgent: AgentDefinition {
    package init() {}

    package static let profile = AgentProfile(
        kind: .codex,
        files: AgentFileSet(
            agent: AgentKind.codex.rawValue,
            reader: "Codex",
            roots: ["AGENTS.md", ".codex", ".agents", "AGENTS.override.md"],
            folders: [".codex", ".agents"],
            // Codex writes nothing into a project's `.codex`; these are there when `CODEX_HOME` names it.
            neverCarried: [
                "auth.json", ".credentials.json", "sessions", "archived_sessions", "history.jsonl",
                "session_index.jsonl", "log", "worktrees", "packages", "cache", "tmp", ".tmp", "shell_snapshots",
                "*.sqlite", "*.sqlite-shm", "*.sqlite-wal",
            ].map { ".codex/\($0)" }
        ),
        worktrees: AgentWorktreeConvention(
            id: AgentKind.codex.rawValue,
            displayName: "Codex",
            // The Codex app's: `~/.codex/worktrees/<hash>/<repo>`.
            pathRules: [.underHome(".codex/worktrees")],
            gitdirMarkers: ["codex-thread.json"],
            branchPrefixes: ["codex/"]
        ),
        program: AgentProgram(
            resumeCommand: "codex resume",
            sessionsFolder: "~/.codex/sessions",
            folderRules: "AGENTS.md and .agents/skills",
            settingsFile: "~/.codex/config.toml"
        )
    )

    /// A Drakkar started from a Codex tab inherits that tab's id: the shim would take every run for a nested one.
    package static let shellCommand = ShellCommand(
        name: "codex",
        agent: .codex,
        emptiedVariables: [DrakkarEnvironment.agentID, CodexVariables.insideCodex],
        flowPluginsVariable: CodexVariables.flowPlugins
    )

    package var kind: AgentKind { .codex }
    package var displayName: String { "Codex" }
    package var productName: String { "Codex" }
    package var maker: String { "OpenAI" }
    package var mark: String { "⬡" }
    package var installGuide: URL? { URL(string: "https://developers.openai.com/codex/cli") }
    package var signInCommand: String { "codex login" }
    package var asksToSignIn: Bool { false }
    package var tellsCost: Bool { false }
    package var tellsContext: Bool { false }
    package var takesTypedText: Bool { false }
    package var minimumVersion: AgentVersion? { AgentVersion("0.180.0") }
    package var updateCommand: String { "codex update" }
    package var abilities: Set<AgentAbility> { [.ask, .scratch, .inbox, .automations, .flows] }
    package var instructionFiles: String { "AGENTS.md and skills" }
    package var profile: AgentProfile { Self.profile }
    package var flowDialect: (any FlowDialect)? { CodexFlowDialect() }
    package var timings: AgentTimings { AgentTimings(wakeGrace: .seconds(3), promptGrace: .seconds(30)) }
    package var permissionModes: [AgentPermissionMode] { CodexPermissionMode.allCases.map(\.mode) }
    package var models: [AgentModel] {
        [
            AgentModel(id: "gpt-6.3-astra", label: "GPT-6.3-Astra"),
            AgentModel(id: "gpt-6.2-sol", label: "GPT-6.2-Sol"),
            AgentModel(id: "gpt-6.1-terra", label: "GPT-6.1 Terra"), AgentModel(id: "gpt-6-luna", label: "GPT-6-Luna"),
        ]
    }
    package var newAutomationModel: String? { nil }
    package var automationTools: [AutomationToolName] { [.anyCommand, .network, .webSearch, .subagents] }
    package var automationCommandNotes: AutomationCommandNotes {
        AutomationCommandNotes(
            any: "Runs any command; it can read the files on this Mac, and writes only to data/.",
            only: "Read-only commands like ls, cat and rg also run. Each can read the files on this Mac and writes "
                + "only to data/."
        )
    }
    package var proxyProbe: AgentProxyProbe { AgentProxyProbe(host: "api.openai.com") }
    package var shellCommand: ShellCommand? { Self.shellCommand }
    package var sessionVariables: SessionVariables {
        SessionVariables(names: CodexVariables.ofSessions, prefix: "CODEX_SANDBOX")
    }

    package func ownsVariable(_ name: String) -> Bool {
        name.hasPrefix("CODEX_") || name.hasPrefix("OPENAI_")
    }

    package func newSessionID() -> String? { nil }

    /// Codex runs no command of the user's for its status line: its server tells the model and the limits.
    package func usage(statusLine body: Data) throws -> AgentUsage { throw NoStatusLine() }

    private struct NoStatusLine: Error {}

    /// The version in what `codex --version` prints: `codex-cli 0.180.0`.
    package static func version(in output: String) -> String? {
        output.split(whereSeparator: \.isWhitespace).map(String.init).first {
            $0.wholeMatch(of: /\d+(\.\d+)+.*/.asciiOnlyDigits()) != nil
        }
    }

    package func readableHeadlessLines(of line: Data, servers: Set<String>) -> [RunOutputLine] {
        CodexRunReader.readableLines(of: line, servers: servers)
    }

    package func headlessFailureExplanation(of code: String) -> RunFailureExplanation? {
        CodexRunFailure(rawValue: code)?.explanation
    }

    package func toolTitle(_ tool: String) -> String {
        CodexTools.title(tool) ?? MCPToolName(tool)?.title ?? tool
    }

    /// The words after `codex` of the tab script: the options of the tab's server, `--`, and the window's own.
    ///
    /// Codex refuses permissions on the command line of a resumed session, so they go to the server.
    package func command(for request: AgentCommandRequest) throws(AgentLaunchError) -> AgentCommand {
        guard let files = request.files.read(as: CodexLaunchFiles.self) else { throw .filesMissing }
        let server: [String]
        var automation: [String: String] = [:]
        switch request.profile {
        case .regular: server = []
        case .clean(let mode): server = CodexPermissionMode(mode).serverOptions
        case .automationSession(_, let own, _):
            guard let files = own.read(as: CodexAutomationFiles.self) else { throw .filesMissing }
            (server, automation) = (files.options, files.environment)
        }
        let prompt = request.session.prompt.map { ["--", $0] } ?? []
        let socket = files.sockets.path(forPane: request.agentID)
        let flow = request.profile == .regular ? request.flowFolders.first.map(PathKey.plain) : nil
        return AgentCommand(
            arguments: [socket, flow ?? "", Self.skills(for: request, flow: flow) ?? ""] + server + ["--"]
                + Self.words(of: request.session) + prompt,
            environment: automation.merging([
                DrakkarEnvironment.agentID: request.agentID,
                DrakkarEnvironment.token: request.token,
                DrakkarEnvironment.hookURL: request.hookURL,
            ]) { _, own in own }.merging(request.asksTrust ? [CodexVariables.asksTrust: "1"] : [:]) { own, _ in own },
            liveSourceAddress: socket
        )
    }

    private static func words(of session: AgentStart) -> [String] {
        switch session {
        case .new, .request: []
        case .resume(let id): ["resume", id]
        case .fork(let id, _): ["fork", id]
        }
    }

    /// The folders of skills of a tab; the session of an automation knows its own from its run.
    private static func skills(for request: AgentCommandRequest, flow: String?) -> String? {
        switch request.profile {
        case .regular: flow.map(CodexFlowDialect.skillsFolder(in:))
        case .clean: request.folder.map { PathText.appending(SharedAgentFiles.skills, to: $0) }
        case .automationSession: nil
        }
    }
}

package enum CodexVariables {
    /// Codex sets it for the commands it runs.
    package static let insideCodex = "CODEX_THREAD_ID"
    package static let flowPlugins = "DRAKKAR_CODEX_FLOWS"
    /// The folder built of the tab's flow (``CodexFlowDialect``), as the commands of its hooks name it.
    package static let flow = "DRAKKAR_FLOW"
    /// A folder of the tab's working folder that the sandbox lets Codex write to, for the plans of a flow and its marks:
    /// `.git` is closed to it.
    package static let plans = "DRAKKAR_PLANS"
    package static let asksTrust = "DRAKKAR_ASKS_TRUST"
    package static let signIn: Set<String> = ["CODEX_API_KEY", "CODEX_ACCESS_TOKEN"]
    static let ofSessions: Set<String> = [
        insideCodex, "CODEX_SESSION_ID", "CODEX_TOOL_CALL_ID", "CODEX_SNAPSHOT_SOURCE",
    ]
}
