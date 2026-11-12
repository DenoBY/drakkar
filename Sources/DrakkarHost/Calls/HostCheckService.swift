import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// `host.check`: what the machine offers its automations and what it is, looked at on each call; and when this host
/// started.
///
/// The handshake and a daemon's handover and shutdown, the other `host.*` calls, the engine answers before any
/// service.
struct HostCheckService: CallService {
    let platform: any HostPlatform
    /// When the engine started: Settings › Machines tells how long the host is up.
    let started: Date

    var group: String { "host" }

    func answer(_ call: HostCall) async throws -> CallReply {
        guard call.method == RPCMethod.hostCheck.name else {
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
        return .value(
            HostCheck(
                sandbox: await platform.sandboxCheck(),
                machine: await platform.machineFacts(),
                startedAt: Timestamp(started)
            )
        )
    }
}
