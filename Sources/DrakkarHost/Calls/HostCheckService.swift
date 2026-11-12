import DrakkarProtocol

/// `host.check`: what the machine offers its automations, looked at on each call.
///
/// The handshake and a daemon's handover and shutdown, the other `host.*` calls, the engine answers before any
/// service.
struct HostCheckService: CallService {
    let platform: any HostPlatform

    var group: String { "host" }

    func answer(_ call: HostCall) async throws -> CallReply {
        guard call.method == RPCMethod.hostCheck.name else {
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
        return .value(HostCheck(sandbox: await platform.sandboxCheck()))
    }
}
