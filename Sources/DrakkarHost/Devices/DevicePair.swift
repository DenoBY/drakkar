import DrakkarLink

package struct DevicePair: Sendable, Equatable {
    package let device: HostEngine.DeviceID
    package let room: RoomNumber
    package let identity: LinkIdentity
    package let peer: LinkPeer
    package let push: AgreementPublicKey
    package let machine: RelayMachine
    package let servers: [SigningPublicKey]
    package let removal: Signature?
    package let timesNamed: Int

    package init(
        device: HostEngine.DeviceID,
        room: RoomNumber,
        identity: LinkIdentity,
        peer: LinkPeer,
        push: AgreementPublicKey,
        machine: RelayMachine,
        servers: [SigningPublicKey] = [],
        removal: Signature? = nil,
        timesNamed: Int = 0
    ) {
        self.device = device
        self.room = room
        self.identity = identity
        self.peer = peer
        self.push = push
        self.machine = machine
        self.servers = servers
        self.removal = removal
        self.timesNamed = timesNamed
    }

    func keepsConnection(of other: DevicePair) -> Bool {
        device == other.device && room == other.room && peer == other.peer && push == other.push
            && machine == other.machine && removal == other.removal && identity.publicKeys == other.identity.publicKeys
    }

    package static func == (one: DevicePair, other: DevicePair) -> Bool {
        one.keepsConnection(of: other) && one.servers == other.servers && one.timesNamed == other.timesNamed
    }
}
