import DrakkarProtocol

protocol DevicesEngine: AreaEngine {
    func accept(_ transport: any HostTransport, from peer: HostEngine.Peer) async
    func disconnect(_ device: HostEngine.DeviceID) async
}

extension HostEngine: DevicesEngine {}
