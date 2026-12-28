import DrakkarLink

package struct DevicePair: Sendable, Equatable {
    package let device: HostEngine.DeviceID
    package let room: RoomNumber
    package let identity: LinkIdentity
    package let peer: LinkPeer
    package let machine: RelayMachine

    package init(
        device: HostEngine.DeviceID,
        room: RoomNumber,
        identity: LinkIdentity,
        peer: LinkPeer,
        machine: RelayMachine
    ) {
        self.device = device
        self.room = room
        self.identity = identity
        self.peer = peer
        self.machine = machine
    }

    package static func == (one: DevicePair, other: DevicePair) -> Bool {
        one.device == other.device && one.room == other.room && one.peer == other.peer
            && one.machine == other.machine && one.identity.publicKeys == other.identity.publicKeys
    }
}
