import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

typealias AgentPathReading = @Sendable () async -> String?
typealias AgentProxyReading = @Sendable () async -> AgentProxy?

protocol BackgroundAgentParts {
    func hostAdapter(path: @escaping AgentPathReading, proxy: @escaping AgentProxyReading) -> any HostAgentAdapter
    /// Runs the agent without a terminal; `nil` for an agent that has no such runs.
    func headlessRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading)
        -> (any AgentHeadlessRunning)?
}

protocol AgentParts: BackgroundAgentParts {
    func askRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading) -> (any AgentAskRunning)?
    func adapter(shim: ShellIntegration) -> any AgentAdapter
    var proxySettings: AgentProxySettings? { get }
    var oldFlows: (any OldFlows)? { get }
    /// Moves the agent's sessions with a workspace; `nil` for an agent whose sessions stay.
    var moveAgent: (@Sendable (_ configuredPath: String?, _ proxy: AgentProxy?) -> any MoveAgent)? { get }
}

enum AgentAssembly {
    static func app(_ environment: LaunchEnvironment) -> [AgentKind: any AgentParts] {
        [.claude: ClaudeParts(environment: environment), .codex: CodexParts(environment: environment)]
    }

    /// Why the call an agent's own hook was given may not run in an automation with `allowed` commands, `nil` when it may.
    static func refusal(ofCall input: Data, allowed: [String]) -> String? {
        CodexCommandGate(allowed: allowed).refusal(ofCall: input)
    }

    static func background(environment: [String: String]) -> [AgentKind: any BackgroundAgentParts] {
        [
            .claude: ClaudeBackgroundParts(environment: environment),
            .codex: CodexBackgroundParts(environment: environment),
        ]
    }
}
