import Testing

@testable import DrakkarLink

let cryptography = SwiftCryptography()

func newIdentity() throws -> LinkIdentity {
    try LinkIdentity(
        link: cryptography.newAgreementKey(),
        relay: cryptography.newSigningKey(),
        cryptography: cryptography
    )
}

/// `#require` cannot take a call that mutates.
func required<Value>(_ value: Value?) throws -> Value {
    try #require(value)
}

let room = RoomNumber(leading: Array(repeating: 9, count: 16))

struct PairOfEnds {
    let phoneIdentity: LinkIdentity
    let machineIdentity: LinkIdentity
    var phone: PhoneSide
    var machine: MachineSide
    var now: Duration = .seconds(1000)

    init() throws {
        phoneIdentity = try newIdentity()
        machineIdentity = try newIdentity()
        phone = PhoneSide(room: room, identity: phoneIdentity, cryptography: cryptography)
        machine = MachineSide(
            room: room,
            identity: machineIdentity,
            phone: phoneIdentity.publicKeys,
            cryptography: cryptography
        )
    }

    var machineID: MachineID { MachineID(of: machineIdentity.publicKeys.relay, cryptography: cryptography) }

    mutating func startChannel() throws -> (number: ChannelNumber, hello: Envelope) {
        let number = try phone.open(to: machineIdentity.publicKeys, at: now)
        let hello = phone.table.next(at: now)
        return (number, try required(hello))
    }

    struct Unproven {
        var number: ChannelNumber
        var hello: Envelope
        var proof: Envelope
    }

    mutating func openUnproven() throws -> Unproven {
        let (number, hello) = try startChannel()
        machine.receive(hello, at: now)
        let answer = try required(machine.table.next(at: now))
        phone.receive(answer, at: now)
        let proof = try required(phone.table.next(at: now))
        return Unproven(number: number, hello: hello, proof: proof)
    }

    mutating func openChannel() throws -> ChannelNumber {
        let channel = try openUnproven()
        machine.receive(channel.proof, at: now)
        _ = phone.table.takeEvents()
        _ = machine.table.takeEvents()
        return channel.number
    }

    mutating func settle() {
        while true {
            if let envelope = phone.table.next(at: now) {
                machine.receive(envelope, at: now)
            } else if let envelope = machine.table.next(at: now) {
                phone.receive(envelope, at: now)
            } else {
                return
            }
        }
    }
}

func pairOfCores(at now: Duration = .zero) throws -> (phone: ChannelCore, machine: ChannelCore) {
    let keys = [1, 2].map { CipherKey(leading: Array(repeating: UInt8($0), count: 32)) }
    func cipher(_ index: Int) -> CipherState { CipherState(key: keys[index], cryptography: cryptography) }
    let number = ChannelNumber(leading: Array(repeating: 1, count: 8))
    let machine = MachineID(leading: Array(repeating: 2, count: 16))
    return (
        ChannelCore(
            number: number,
            machine: machine,
            ciphers: (cipher(0), cipher(1)),
            speaksFirst: false,
            at: now
        ),
        ChannelCore(
            number: number,
            machine: machine,
            ciphers: (cipher(1), cipher(0)),
            speaksFirst: false,
            at: now
        )
    )
}

func pattern(_ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }
}
