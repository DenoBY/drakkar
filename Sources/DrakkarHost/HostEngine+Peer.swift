import DrakkarLink
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension HostEngine {
    package struct DeviceID: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }
    }

    /// Who is at the other end of a connection, as the transport that took it knows.
    ///
    /// Never by the client's word: every process of the user reaches a server's socket, an agent there too, which could
    /// name itself anything and then allow its own asks.
    package enum Peer: Sendable, Hashable {
        /// The window of the app the engine runs in.
        case window
        case stranger(pid: Int32)
        /// A Mac over ssh, or a daemon.
        case socket
        /// A Mac over ssh that proved its key, until this connection ends.
        case provenWindow(SigningPublicKey)
        case device(DeviceID)
        #if DEBUG
            /// A test's or a scenario's stand-in for one who answers away from the agents' terminals.
            case responder
        #endif

        /// Whether agents wait for an answer from it: the others show the asks, but the user has the terminal there.
        var holdsAsks: Bool {
            switch self {
            case .window, .stranger, .socket, .provenWindow: false
            case .device: true
            #if DEBUG
                case .responder: true
            #endif
            }
        }

        var mayAnswerAsks: Bool {
            switch self {
            case .window, .provenWindow, .device: true
            case .stranger, .socket: false
            #if DEBUG
                case .responder: true
            #endif
            }
        }

        /// Whether it has tabs to retire and settings to save when the engine asks for it.
        var appliesWindowActions: Bool {
            switch self {
            case .window, .socket, .provenWindow: true
            case .stranger, .device: false
            #if DEBUG
                case .responder: false
            #endif
            }
        }

        var device: DeviceID? {
            if case .device(let id) = self { id } else { nil }
        }

        /// A daemon of an earlier build shows itself only by the socket it took, which the handover checks.
        private static let callsOfStrangers: Set<String> = [RPCMethod.handover.name]

        func mayCall(_ method: String) -> Bool {
            if case .stranger = self { return Self.callsOfStrangers.contains(method) }
            if method.prefix(while: { $0 != "." }) == DeviceCall.group { return mayCallDevices(method) }
            return device == nil || DeviceRights.calls.contains(method)
        }

        // Whoever may pair a device may answer the agents: an agent on a socket never.
        private func mayCallDevices(_ method: String) -> Bool {
            switch self {
            case .window: true
            case .socket: ServerDeviceCall.proofMethods.contains(method)
            case .provenWindow: method == ServerDeviceCall.syncMethod
            case .stranger, .device: false
            #if DEBUG
                case .responder: false
            #endif
            }
        }

        func mayFollow(_ topics: Set<EventTopic>) -> Bool {
            if case .stranger = self { return false }
            if topics.contains(.devices), self != .window { return false }
            return device == nil || topics.isSubset(of: DeviceRights.topics)
        }

        func told(_ event: HostEvent) -> HostEvent {
            device == nil ? event : DeviceRights.changed(event, telling: event.body) ?? event
        }

        func mayHear(_ body: HostEventBody) -> Bool {
            device == nil || DeviceRights.mayHear(body)
        }

        func keepsOutcome(of method: String) -> Bool {
            device == nil || DeviceRights.changes.contains(method)
        }

        var largestRequest: Int { device == nil ? .max : DeviceRights.largestRequest }

        var mostWork: Int { device == nil ? .max : DeviceRights.mostWork }

        var mostTerminals: Int { device == nil ? .max : DeviceRights.mostTerminals }

        var mostFilesOnTheirWay: Int { device == nil ? .max : DeviceRights.mostFilesOnTheirWay }

        var mostConversations: Int { device == nil ? .max : DeviceRights.mostConversations }

        var mostChangeReads: Int { device == nil ? .max : DeviceRights.mostChangeReads }

        var mostBeginnings: Int { device == nil ? .max : DeviceRights.mostBeginnings }

        var mostMessages: Int { device == nil ? .max : DeviceRights.mostMessages }

        var longestText: Int { device == nil ? .max : DeviceRights.longestText }

        var mostUnreadMessages: Int { device == nil ? .max : DeviceRights.mostUnreadMessages }

        var uploadPatience: Duration? { device == nil ? nil : DeviceRights.uploadPatience }

        /// A device reads the connections of others in the events: under their names it would end or read for them.
        func origin(of connection: UUID) -> String {
            let name = if case .stranger = self { "stranger" } else { device?.rawValue }
            return name.map { ChangeOrigin.of(device: $0, on: connection.uuidString) } ?? connection.uuidString
        }
    }
}

struct ToldEvent {
    private let json: [UInt8]
    private let jsonOfDevices: [UInt8]

    init?(_ event: HostEvent, telling body: HostEventBody) {
        guard let json = Self.notification(of: event) else { return nil }
        self.json = json
        guard let changed = DeviceRights.changed(event, telling: body) else {
            jsonOfDevices = json
            return
        }
        guard let jsonOfDevices = Self.notification(of: changed) else { return nil }
        self.jsonOfDevices = jsonOfDevices
    }

    func json(for peer: HostEngine.Peer) -> [UInt8] { peer.device == nil ? json : jsonOfDevices }

    private static func notification(of event: HostEvent) -> [UInt8]? {
        try? RPCCoding.encode(RPCNotification(method: RPCNotificationMethod.event.name, params: event))
    }
}
