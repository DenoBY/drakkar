import DrakkarLink
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol DevicesEngine: AreaEngine {
    var pairedDevices: PairedDevices { get }
    nonisolated var identity: HostEngine.Identity { get }
    var runId: UUID { get }
    var connectedDevices: Set<HostEngine.DeviceID> { get }

    func accept(_ transport: any HostTransport, from peer: HostEngine.Peer) async
    func disconnect(_ device: HostEngine.DeviceID) async
    func cut(_ device: HostEngine.DeviceID)
    func cutWindows(provenBy owner: SigningPublicKey)
    func keep(_ challenge: Challenge, for connection: FrameConnection) -> UUID?
    func takeChallenge(of connection: FrameConnection) -> (number: UUID, challenge: Challenge)?
    func windowProved(by owner: SigningPublicKey, on connection: FrameConnection)
    func pairedDevicesChanged(_ hasPairs: Bool)
    func sourceHasPairs(_ hasPairs: Bool)
    func pushLineOpened(_ line: PushLine, to device: HostEngine.DeviceID)
    func pushLineClosed(_ id: UUID, to device: HostEngine.DeviceID)
    func pushReplied(_ reply: PushReply, from device: HostEngine.DeviceID)
    func publish(_ body: HostEventBody, key: String)
    func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection)
    func send(_ failure: RPCFailure, on connection: FrameConnection)
}

extension DevicesEngine {
    var devices: DeviceRegistry? { pairedDevices.registry }
    var serverDevices: ServerDevices? { pairedDevices.ofServer }
}

extension HostEngine: DevicesEngine {
    func sourceHasPairs(_ hasPairs: Bool) {
        if devices == nil { pairedDevicesChanged(hasPairs) }
    }
}
