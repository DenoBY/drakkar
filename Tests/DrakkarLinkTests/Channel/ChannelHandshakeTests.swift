import Testing

@testable import DrakkarLink

struct ChannelHandshakeTests {
    private func noChannel(_ number: ChannelNumber, _ ends: PairOfEnds) -> Envelope {
        Envelope(.noChannel, machine: ends.machineID, channel: number)
    }

    @Test
    func channelOpensForTheMachineOnlyAfterAMessageOfThePhone() throws {
        var ends = try PairOfEnds()
        let channel = try ends.openUnproven()
        let (number, proof) = (channel.number, channel.proof)
        #expect(ends.phone.table.takeEvents() == [.opened(number)])
        #expect(ends.machine.table.takeEvents().isEmpty)
        ends.machine.receive(proof, at: ends.now)
        #expect(ends.machine.table.takeEvents() == [.opened(number)])

        _ = ends.phone.table.offer([1, 2], to: number)
        _ = ends.machine.table.offer([3], to: number)
        ends.settle()
        #expect(ends.machine.table.takeEvents() == [.received(number, [1, 2])])
        #expect(ends.phone.table.takeEvents() == [.received(number, [3])])
    }

    @Test
    func anotherPhoneIsRefused() throws {
        var ends = try PairOfEnds()
        let stranger = try LinkIdentity(
            link: cryptography.newAgreementKey(),
            relay: ends.phoneIdentity.relay,
            cryptography: cryptography
        )
        ends.phone = PhoneSide(room: room, identity: stranger, cryptography: cryptography)
        try expectRefusal(&ends)
    }

    @Test
    func anotherMachineCannotAnswer() throws {
        var ends = try PairOfEnds()
        let impostor = try LinkIdentity(
            link: cryptography.newAgreementKey(),
            relay: ends.machineIdentity.relay,
            cryptography: cryptography
        )
        ends.machine = MachineSide(
            room: room,
            identity: impostor,
            phone: ends.phoneIdentity.publicKeys,
            cryptography: cryptography
        )
        try expectRefusal(&ends)
    }

    @Test
    func anotherRoomIsRefused() throws {
        var ends = try PairOfEnds()
        let other = RoomNumber(leading: Array(repeating: 8, count: 16))
        ends.phone = PhoneSide(room: other, identity: ends.phoneIdentity, cryptography: cryptography)
        try expectRefusal(&ends)
    }

    @Test
    func anotherRelayKeyOfThePhoneIsRefused() throws {
        var ends = try PairOfEnds()
        let other = try LinkIdentity(
            link: ends.phoneIdentity.link,
            relay: cryptography.newSigningKey(),
            cryptography: cryptography
        )
        ends.phone = PhoneSide(room: room, identity: other, cryptography: cryptography)
        try expectRefusal(&ends)
    }

    private func expectRefusal(_ ends: inout PairOfEnds) throws {
        let number = try ends.startChannel()
        ends.machine.receive(number.hello, at: ends.now)
        let answer = try required(ends.machine.table.next(at: ends.now))
        #expect(answer.kind == .noChannel)
        #expect(ends.machine.handshakeDeadline == nil)
        ends.phone.receive(Envelope(.noChannel, machine: number.hello.machine, channel: number.number), at: ends.now)
        #expect(ends.phone.table.takeEvents() == [.ended(number.number, .closedThere)])
    }

    private func hello(_ ends: PairOfEnds, prologue: [UInt8], payload: [UInt8]) throws -> Envelope {
        var state = try HandshakeState(
            .kk,
            role: .initiator,
            prologue: prologue,
            key: ends.phoneIdentity.link,
            remoteKey: ends.machineIdentity.publicKeys.link,
            cryptography: cryptography
        )
        let number = ChannelNumber(leading: cryptography.randomBytes(8))
        return Envelope(.handshake, machine: ends.machineID, channel: number, body: try state.write(payload))
    }

    @Test
    func prologueNamesTheVersionTheRoomAndBothRelayKeys() throws {
        let ends = try PairOfEnds()
        let phone = ends.phoneIdentity.publicKeys.relay
        let machine = ends.machineIdentity.publicKeys.relay
        let prologue = ChannelHandshake.prologue(room: room, phone: phone, machine: machine)
        #expect(prologue == Array("drakkar-link/1/channel".utf8) + room.bytes + phone.bytes + machine.bytes)

        var same = ends
        same.machine.receive(try hello(ends, prologue: prologue, payload: []), at: ends.now)
        #expect(same.machine.table.next(at: ends.now)?.kind == .handshake)

        let nextVersion = Array("drakkar-link/2/channel".utf8) + prologue.dropFirst(22)
        var other = ends
        other.machine.receive(try hello(ends, prologue: nextVersion, payload: []), at: ends.now)
        #expect(other.machine.table.next(at: ends.now)?.kind == .noChannel)
    }

    @Test
    func handshakeThatCarriesSomethingIsRefused() throws {
        var ends = try PairOfEnds()
        let prologue = ChannelHandshake.prologue(
            room: room,
            phone: ends.phoneIdentity.publicKeys.relay,
            machine: ends.machineIdentity.publicKeys.relay
        )
        ends.machine.receive(try hello(ends, prologue: prologue, payload: [1]), at: ends.now)
        #expect(ends.machine.table.next(at: ends.now)?.kind == .noChannel)
        #expect(ends.machine.handshakeDeadline == nil)

        let (number, hello) = try ends.startChannel()
        var responder = try HandshakeState(
            .kk,
            role: .responder,
            prologue: prologue,
            key: ends.machineIdentity.link,
            remoteKey: ends.phoneIdentity.publicKeys.link,
            cryptography: cryptography
        )
        _ = try responder.read(hello.body)
        let answer = Envelope(.handshake, machine: hello.machine, channel: number, body: try responder.write([1]))
        ends.phone.receive(answer, at: ends.now)
        #expect(ends.phone.table.takeEvents() == [.ended(number, .broken)])
    }

    @Test
    func repeatedHelloNeitherOpensNorBreaksAnything() throws {
        var ends = try PairOfEnds()
        let channel = try ends.openUnproven()
        let (number, proof) = (channel.number, channel.proof)
        ends.machine.receive(proof, at: ends.now)
        _ = ends.phone.table.takeEvents()
        _ = ends.machine.table.takeEvents()

        ends.machine.receive(channel.hello, at: ends.now)
        #expect(ends.machine.table.next(at: ends.now) == nil)

        let copy = ChannelNumber(leading: Array(repeating: 5, count: 8))
        let repeated = Envelope(.handshake, machine: ends.machineID, channel: copy, body: channel.hello.body)
        ends.machine.receive(repeated, at: ends.now)
        #expect(ends.machine.table.next(at: ends.now)?.kind == .handshake)
        ends.machine.receive(Envelope(.message, machine: proof.machine, channel: copy, body: proof.body), at: ends.now)
        #expect(ends.machine.table.next(at: ends.now) == noChannel(copy, ends))
        #expect(ends.machine.table.takeEvents().isEmpty)

        _ = ends.phone.table.offer([1], to: number)
        ends.settle()
        #expect(ends.machine.table.takeEvents() == [.received(number, [1])])
    }

    @Test
    func newerHandshakeTakesThePlaceOfOneNotProven() throws {
        var ends = try PairOfEnds()
        let first = try ends.openUnproven()
        let second = try ends.openUnproven()
        ends.machine.receive(first.proof, at: ends.now)
        #expect(ends.machine.table.next(at: ends.now) == noChannel(first.number, ends))
        ends.machine.receive(second.proof, at: ends.now)
        #expect(ends.machine.table.takeEvents() == [.opened(second.number)])
    }

    @Test
    func unprovenHandshakeLastsFifteenSeconds() throws {
        var ends = try PairOfEnds()
        let proof = try ends.openUnproven().proof
        #expect(ends.machine.handshakeDeadline == ends.now + .seconds(15))
        var inTime = ends
        inTime.machine.expire(at: ends.now + .seconds(14))
        inTime.machine.receive(proof, at: ends.now + .seconds(14))
        #expect(inTime.machine.table.takeEvents() == [.opened(proof.channel)])

        ends.machine.receive(proof, at: ends.now + .seconds(15))
        #expect(ends.machine.table.takeEvents().isEmpty)
        #expect(ends.machine.table.next(at: ends.now) == noChannel(proof.channel, ends))
    }

    @Test
    func phoneWaitsForAnAnswerFifteenSeconds() throws {
        var ends = try PairOfEnds()
        let (number, hello) = try ends.startChannel()
        ends.phone.expire(at: ends.now + .seconds(14))
        #expect(ends.phone.table.takeEvents().isEmpty)
        ends.phone.expire(at: ends.now + .seconds(15))
        #expect(ends.phone.table.takeEvents() == [.ended(number, .notAnswered)])

        ends.machine.receive(hello, at: ends.now)
        ends.settle()
        #expect(ends.phone.table.takeEvents().isEmpty)
        #expect(ends.machine.table.takeEvents().isEmpty)
    }

    @Test
    func newChannelEndsTheOldOnlyOnceProven() throws {
        var ends = try PairOfEnds()
        let old = try ends.openChannel()
        let newer = try ends.openUnproven()
        _ = ends.phone.table.takeEvents()
        _ = ends.phone.table.offer([1], to: old)
        let late = try required(ends.phone.table.next(at: ends.now))
        ends.machine.receive(late, at: ends.now)
        #expect(ends.machine.table.takeEvents() == [.received(old, [1])])

        ends.machine.receive(newer.proof, at: ends.now)
        #expect(ends.machine.table.takeEvents() == [.ended(old, .replaced), .opened(newer.number)])
        ends.settle()
        #expect(ends.phone.table.takeEvents() == [.ended(old, .closedThere)])

        ends.machine.receive(late, at: ends.now)
        #expect(ends.machine.table.next(at: ends.now) == noChannel(old, ends))
        #expect(ends.machine.table.takeEvents().isEmpty)
        #expect(ends.machine.table.contains(newer.number))
    }

    @Test
    func forgedMessageEndsTheChannelOnBothEnds() throws {
        var ends = try PairOfEnds()
        let number = try ends.openChannel()
        let forged = Envelope(.message, machine: ends.machineID, channel: number, body: Array(repeating: 1, count: 40))
        ends.machine.receive(forged, at: ends.now)
        #expect(ends.machine.table.takeEvents() == [.ended(number, .broken)])
        #expect(ends.machine.table.offer([1], to: number) == nil)
        ends.settle()
        #expect(ends.phone.table.takeEvents() == [.ended(number, .closedThere)])
    }

    @Test
    func machineThatRestartedSaysSoToAnyMessage() throws {
        var ends = try PairOfEnds()
        let number = try ends.openChannel()
        ends.machine = MachineSide(
            room: room,
            identity: ends.machineIdentity,
            phone: ends.phoneIdentity.publicKeys,
            cryptography: cryptography
        )
        _ = ends.phone.table.offer([1], to: number)
        ends.settle()
        #expect(ends.phone.table.takeEvents() == [.ended(number, .closedThere)])
    }

    @Test
    func noChannelOfAnotherNumberOrMachineEndsNothingAndGetsNoAnswer() throws {
        var ends = try PairOfEnds()
        let number = try ends.openChannel()
        let otherNumber = ChannelNumber(leading: Array(repeating: 5, count: 8))
        let otherMachine = MachineID(leading: Array(repeating: 5, count: 16))
        ends.phone.receive(noChannel(otherNumber, ends), at: ends.now)
        ends.machine.receive(noChannel(otherNumber, ends), at: ends.now)
        ends.phone.receive(Envelope(.noChannel, machine: otherMachine, channel: number), at: ends.now)
        #expect(ends.phone.table.next(at: ends.now) == nil)
        #expect(ends.machine.table.next(at: ends.now) == nil)
        #expect(ends.phone.table.takeEvents().isEmpty)
        #expect(ends.machine.table.takeEvents().isEmpty)

        ends.machine.receive(noChannel(number, ends), at: ends.now)
        #expect(ends.machine.table.takeEvents() == [.ended(number, .closedThere)])
        #expect(ends.machine.table.next(at: ends.now) == nil)
    }

    @Test
    func phoneSaysNothingToAMessageOfAnUnknownChannel() throws {
        var ends = try PairOfEnds()
        let number = ChannelNumber(leading: Array(repeating: 5, count: 8))
        for kind in [Envelope.Kind.handshake, .message, .noChannel] {
            ends.phone.receive(Envelope(kind, machine: ends.machineID, channel: number, body: [1]), at: ends.now)
        }
        #expect(ends.phone.table.next(at: ends.now) == nil)
        #expect(ends.phone.table.takeEvents().isEmpty)
    }

    @Test
    func otherSideGoneEndsItsChannelsAndHandshakes() throws {
        var ends = try PairOfEnds()
        let open = try ends.openChannel()
        let (waiting, _) = try ends.startChannel()
        let other = MachineID(leading: Array(repeating: 5, count: 16))
        ends.phone.left(.machine(other))
        #expect(ends.phone.table.takeEvents().isEmpty)
        ends.phone.left(.machine(ends.machineID))
        #expect(Set(ends.phone.table.takeEvents()) == [.ended(open, .peerOffline), .ended(waiting, .peerOffline)])

        let proof = try ends.openUnproven().proof
        ends.machine.left(.phone)
        #expect(ends.machine.table.takeEvents() == [.ended(open, .peerOffline)])
        ends.machine.receive(proof, at: ends.now)
        #expect(ends.machine.table.takeEvents().isEmpty)
        #expect(ends.machine.table.next(at: ends.now) == noChannel(proof.channel, ends))
    }

    @Test
    func dayOldChannelIsClosedOnBothEnds() throws {
        var ends = try PairOfEnds()
        let number = try ends.openChannel()
        ends.now += .seconds(24 * 60 * 60)
        _ = ends.machine.table.offer([1], to: number)
        ends.settle()
        #expect(ends.machine.table.takeEvents() == [.ended(number, .expired)])
        #expect(ends.phone.table.takeEvents() == [.ended(number, .closedThere)])
    }

    @Test
    func closedChannelSendsWhatItHasAndThenSaysSo() throws {
        var ends = try PairOfEnds()
        let number = try ends.openChannel()
        let bytes = pattern(100_000)
        _ = ends.phone.table.offer(bytes, to: number)
        ends.phone.table.close(number, at: ends.now)
        #expect(ends.phone.table.offer([1], to: number) == nil)
        ends.settle()
        let arrived = ends.machine.table.takeEvents()
        #expect(arrived.last == .ended(number, .closedThere))
        let received = arrived.flatMap { event -> [UInt8] in
            if case .received(_, let bytes) = event { bytes } else { [] }
        }
        #expect(received == bytes)
        #expect(ends.phone.table.takeEvents() == [.ended(number, .closedHere)])
    }

    @Test
    func closedChannelNobodyReadsIsGivenUp() throws {
        var ends = try PairOfEnds()
        let number = try ends.openChannel()
        _ = ends.phone.table.offer(pattern(1_000_000), to: number)
        while ends.phone.table.next(at: ends.now) != nil {}
        ends.phone.table.close(number, at: ends.now)
        #expect(ends.phone.table.nextDeadline == ends.now + ChannelCore.closingLimit)
        ends.phone.table.expire(at: ends.now + ChannelCore.closingLimit - .milliseconds(1))
        #expect(ends.phone.table.takeEvents().isEmpty)
        ends.phone.table.expire(at: ends.now + ChannelCore.closingLimit)
        #expect(ends.phone.table.takeEvents() == [.ended(number, .closedHere)])
        #expect(ends.phone.table.next(at: ends.now) == noChannel(number, ends))
    }

    @Test
    func floodOfHandshakesCostsLittleAndLeavesTheOpenChannel() throws {
        let counting = TestCryptography()
        var ends = try PairOfEnds()
        ends.machine = MachineSide(
            room: room,
            identity: ends.machineIdentity,
            phone: ends.phoneIdentity.publicKeys,
            cryptography: counting
        )
        let open = try ends.openChannel()
        func cost(ofHellos numbers: Range<Int>) -> (agreements: Int, answers: Int) {
            let before = counting.agreementCount
            for index in numbers {
                let number = ChannelNumber(leading: withUnsafeBytes(of: index) { Array($0) })
                let body = Array(repeating: UInt8(7), count: 48)
                let hello = Envelope(.handshake, machine: ends.machineID, channel: number, body: body)
                ends.machine.receive(hello, at: ends.now)
            }
            var answers = 0
            while ends.machine.table.next(at: ends.now) != nil { answers += 1 }
            return (counting.agreementCount - before, answers)
        }
        ends.now += .seconds(60)
        let flood = cost(ofHellos: 0..<1000)
        ends.now += .seconds(1)
        let one = cost(ofHellos: 1000..<1001)
        #expect(one.agreements > 0 && one.answers == 1)
        #expect(flood.agreements == HandshakeAllowance.atOnce * one.agreements)
        #expect(flood.answers == HandshakeAllowance.atOnce)

        _ = ends.phone.table.offer([1], to: open)
        ends.settle()
        #expect(ends.machine.table.takeEvents() == [.received(open, [1])])
        ends.now += .seconds(1)
        let next = try ends.openChannel()
        #expect(ends.machine.table.contains(next))
    }

    @Test
    func floodOfUnknownChannelsFillsNoMemory() throws {
        var ends = try PairOfEnds()
        for index in 0..<1000 {
            let number = ChannelNumber(leading: withUnsafeBytes(of: index) { Array($0) })
            ends.machine.receive(Envelope(.message, machine: ends.machineID, channel: number, body: []), at: ends.now)
        }
        var replies = 0
        while ends.machine.table.next(at: ends.now) != nil { replies += 1 }
        #expect(replies == ChannelTable.mostReplies)
    }
}
