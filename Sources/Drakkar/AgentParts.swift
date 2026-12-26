import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

typealias AgentProxyReading = @Sendable () async -> AgentProxy?

protocol BackgroundAgentParts {
    var hostAdapter: any HostAgentAdapter { get }
    func headlessRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading) -> any AgentHeadlessRunning
}

protocol AgentParts: BackgroundAgentParts {
    func askRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading) -> any AgentAskRunning
    func adapter(shim: ShellIntegration) -> any AgentAdapter
    var proxySettings: AgentProxySettings? { get }
    var oldFlows: (any OldFlows)? { get }
    var moveAgent: @Sendable (_ configuredPath: String?, _ proxy: AgentProxy?) -> any MoveAgent { get }
}

enum AgentAssembly {
    static func app(_ environment: LaunchEnvironment) -> [AgentKind: any AgentParts] {
        [.claude: ClaudeParts(environment: environment)]
    }

    static func background(environment: [String: String]) -> [AgentKind: any BackgroundAgentParts] {
        [.claude: ClaudeBackgroundParts(environment: environment)]
    }
}
