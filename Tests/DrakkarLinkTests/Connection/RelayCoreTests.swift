import Testing

@testable import DrakkarLink

struct RelayCoreTests {
    private let identity: LinkIdentity
    private let machines: [LinkPeer]

    init() throws {
        identity = try newIdentity()
        machines = try (0..<3).map { _ in try newIdentity().publicKeys }
    }

    private func core() -> RelayCore<PhoneSide> {
        RelayCore(
            entry: RelayEntry(
                address: "relay.test",
                room: room,
                entrant: .phone(version: "1"),
                identity: identity,
                cryptography: cryptography,
                at: .zero
            ),
            side: PhoneSide(room: room, identity: identity, cryptography: cryptography)
        )
    }

    private func enter(_ core: inout RelayCore<PhoneSide>, limits: RelayLimits = usualLimits) throws {
        let nonce = String(repeating: "a5", count: 32)
        try core.receive(.text(#"{"type":"challenge","nonce":"\#(nonce)"}"#), at: .zero)
        guard case .text = core.next(at: .zero) else {
            Issue.record("no answer to the challenge")
            return
        }
        try core.receive(.text(welcomeText(limits: limits)), at: .zero)
    }

    @Test
    func nothingButTheSignatureIsSaidBeforeTheWelcome() throws {
        var core = core()
        core.ask(.burn)
        _ = try core.side.open(to: machines[0], at: .zero)
        #expect(core.next(at: .zero) == nil)
        try enter(&core)
        #expect(core.next(at: .zero) == .text(RelayRequest.burn.text))
        guard case .bytes(let hello) = core.next(at: .zero) else {
            Issue.record("no handshake")
            return
        }
        #expect(Envelope(hello)?.kind == .handshake)
        #expect(core.next(at: .zero) == nil)
    }

    @Test
    func entryEndsAfterFifteenSeconds() throws {
        var core = core()
        #expect(core.nextMoment(at: .zero) == .seconds(15))
        try core.expire(at: .seconds(14))
        #expect(throws: RelayEnd.notEntered) { try core.expire(at: .seconds(15)) }

        var inside = self.core()
        try enter(&inside)
        try inside.expire(at: .seconds(15))
        #expect(inside.nextMoment(at: .seconds(15)) == nil)
    }

    @Test
    func relayIsHeardAfterTheWelcome() throws {
        var core = core()
        try enter(&core)
        _ = core.takeNews()
        let machine = MachineID(of: machines[0].relay, cryptography: cryptography)
        let number = try core.side.open(to: machines[0], at: .zero)
        try core.receive(.text(#"{"type":"presence","id":"\#(machine)","online":true}"#), at: .zero)
        try core.receive(.text(#"{"type":"servers","keys":["\#(machines[0].relay)"]}"#), at: .zero)
        try core.receive(.text(#"{"type":"unknown"}"#), at: .zero)
        try core.receive(.text(#"{"type":"push","channel":"00","result":"unavailable"}"#), at: .zero)
        let reply = PushReply(channel: number, result: .sent)
        try core.receive(.text(#"{"type":"push","channel":"\#(number)","result":"sent"}"#), at: .zero)
        try core.receive(.text(#"{"type":"push-token","stored":true}"#), at: .zero)
        try core.receive(.text(#"{"type":"push-token"}"#), at: .zero)
        try core.receive(.bytes([0x7F]), at: .zero)
        #expect(core.side.table.takeEvents().isEmpty)
        try core.receive(.text(#"{"type":"presence","id":"\#(machine)","online":false}"#), at: .zero)
        #expect(core.side.table.takeEvents() == [.ended(number, .peerOffline)])
        #expect(
            core.takeNews() == [
                .presence(.machine(machine), isOnline: true), .servers([machines[0].relay]),
                .push(reply), .tokenKept(true), .presence(.machine(machine), isOnline: false),
            ]
        )
        #expect(throws: RelayEnd.violation) { try core.receive(.text(welcomeText()), at: .zero) }
        #expect(throws: RelayEnd.violation) { try core.receive(.text("no JSON"), at: .zero) }
    }

    @Test
    func spentAllowanceHoldsMessagesBack() throws {
        var limits = usualLimits
        limits.messagesPerSecond = 10
        limits.burstMessages = 4
        var core = core()
        try enter(&core, limits: limits)
        for _ in 0..<3 { core.ask(.burn) }
        #expect(core.next(at: .zero) != nil)
        #expect(core.next(at: .zero) != nil)
        #expect(core.next(at: .zero) == nil)
        let moment = try #require(core.nextMoment(at: .zero))
        #expect(moment > .milliseconds(111) && moment < .milliseconds(112))
        #expect(core.next(at: moment) != nil)
        #expect(core.nextMoment(at: moment) == nil)
    }

    @Test
    func channelsSendInTurn() throws {
        var table = ChannelTable()
        let numbers = (1...3).map { ChannelNumber(leading: Array(repeating: UInt8($0), count: 8)) }
        for number in numbers {
            let key = CipherKey(leading: Array(repeating: 1, count: 32))
            let cipher = CipherState(key: key, cryptography: cryptography)
            table.add(
                ChannelCore(
                    number: number,
                    machine: MachineID(leading: Array(repeating: 2, count: 16)),
                    ciphers: (cipher, cipher),
                    speaksFirst: false,
                    at: .zero
                )
            )
        }
        for number in numbers.prefix(2) { _ = table.offer(pattern(300_000), to: number) }
        var order = (0..<4).compactMap { _ in table.next(at: .zero)?.channel }
        _ = table.offer([1], to: numbers[2])
        order += (0..<3).compactMap { _ in table.next(at: .zero)?.channel }
        #expect(order == [numbers[0], numbers[1], numbers[0], numbers[1], numbers[2], numbers[0], numbers[1]])
    }
}
