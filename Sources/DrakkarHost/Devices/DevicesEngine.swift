import DrakkarProtocol

protocol DevicesEngine: AreaEngine {
    var devices: DeviceRegistry? { get }
    var connectedDevices: Set<HostEngine.DeviceID> { get }

    func accept(_ transport: any HostTransport, from peer: HostEngine.Peer) async
    func disconnect(_ device: HostEngine.DeviceID) async
    func cut(_ device: HostEngine.DeviceID)
    func pairedDevicesChanged(_ hasPairs: Bool)
    func sourceHasPairs(_ hasPairs: Bool)
    func publish(_ body: HostEventBody, key: String)
    func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection)
    func send(_ failure: RPCFailure, on connection: FrameConnection)
}

extension HostEngine: DevicesEngine {}
