import DrakkarModel
import Synchronization

struct WindowAnswers: Sendable {
    let tools = MCPToolSource()
    let environments: ShellEnvironments
}

final class ShellEnvironments: Sendable {
    private let provider = Mutex<AgentEnvironmentProvider?>(nil)
    private let callers: HookCallerCheck
    private let log: DrakkarLog

    private static let setByTheShim: Set<String> = ["NO_PROXY", "no_proxy"]

    init(callers: HookCallerCheck, log: DrakkarLog) {
        self.callers = callers
        self.log = log
    }

    func set(_ provider: AgentEnvironmentProvider) {
        self.provider.withLock { $0 = provider }
    }

    func answer(_ request: HookRequest) async -> HookAnswer {
        guard let agentID = request.agentID else { return .badRequest }
        guard let provider = provider.withLock({ $0 }), let session = await provider.paneSession(agentID) else {
            return .empty
        }
        let connection = request.connection
        guard callers.admits(paneSession: session, peerPort: connection?.caller, port: connection?.server) else {
            log.error("Secrets asked by a process outside the pane it named refused")
            return .forbidden
        }
        let variables = await provider.secrets(agentID)
        let lines = variables.keys.sorted().compactMap { name -> String? in
            guard SecretReference.isValidName(name), !name.hasPrefix("DRAKKAR_"), !Self.setByTheShim.contains(name),
                let value = variables[name]
            else { return nil }
            return "export \(name)=\(ShellQuote.word(value))\n"
        }
        return HookAnswer(status: HookStatus.ok.code, body: Array(lines.joined().utf8))
    }
}
