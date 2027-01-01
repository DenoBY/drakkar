import DrakkarLink
import DrakkarModel
import DrakkarProtocol

final class PairedDevices {
    struct Caller {
        let id: RequestID
        let window: String
        let peer: HostEngine.Peer
        let connection: FrameConnection
    }

    let registry: DeviceRegistry?
    let ofServer: ServerDevices?
    var areThere = false

    init(registry: DeviceRegistry? = nil, ofServer: ServerDevices? = nil) {
        self.registry = registry
        self.ofServer = ofServer
    }

    var takesCalls: Bool { registry != nil || ofServer != nil }

    func isPaired(_ device: HostEngine.DeviceID) -> Bool? {
        registry?.isPaired(device) ?? ofServer?.isPaired(device)
    }

    func name(of device: HostEngine.DeviceID) -> PlainLine? {
        registry?.name(of: device) ?? ofServer?.name(of: device)
    }

    func kind(of device: HostEngine.DeviceID) -> DeviceKind? { registry?.kind(of: device) }

    func snapshot(of topic: EventTopic, on engine: isolated some DevicesEngine) -> JSONValue? {
        registry?.snapshot(of: topic, on: engine)
    }

    func answer(
        _ method: String,
        _ message: [UInt8],
        for caller: Caller,
        on engine: isolated some DevicesEngine
    ) {
        if let registry {
            let caller = DeviceRegistry.Caller(id: caller.id, window: caller.window, connection: caller.connection)
            registry.answer(method, message, for: caller, on: engine)
        } else if let ofServer {
            let caller = ServerDevices.Caller(id: caller.id, peer: caller.peer, connection: caller.connection)
            ofServer.answer(method, message, for: caller, on: engine)
        }
    }

    func heard(_ news: RelayNews, of device: HostEngine.DeviceID, on engine: isolated some DevicesEngine) async {
        registry?.heard(news, of: device, on: engine)
        await ofServer?.heard(news, of: device, on: engine)
    }

    func channelChanged(of device: HostEngine.DeviceID, on engine: isolated some DevicesEngine) {
        registry?.channelChanged(of: device, on: engine)
    }

    func windowGone(_ window: String, on engine: isolated some DevicesEngine) {
        registry?.windowGone(window, on: engine)
    }
}
