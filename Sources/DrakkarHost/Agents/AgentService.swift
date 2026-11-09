import DrakkarProtocol

/// The `agent.*` group: the agents a client starts in terminals of the host's machine.
struct AgentService: CallService {
    let terminals: any HostTerminals

    var group: String { "agent" }

    func answer(_ call: HostCall) async throws -> CallReply {
        switch call.method {
        case RPCMethod.agentStart.name:
            return .value(try await terminals.open(try call.params(AgentStartParams.self).terminal))
        default:
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
    }
}
