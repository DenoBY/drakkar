import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarLink

@Suite(.hangGuard)
struct RelayConnectionTests {
    private func client() -> HostClient {
        HostClient(
            identity: HostClient.Identity(
                build: "1",
                client: ClientInfo(kind: .ios, id: "phone", name: "iPhone"),
                requiresExactBuild: false
            )
        )
    }

    private func download(_ byteCount: Int, with client: HostClient) async throws -> [UInt8] {
        let (_, stream) = try await client.open(.download, DownloadRequest(byteCount: byteCount))
        var bytes: [UInt8] = []
        for try await chunk in stream { bytes += chunk.bytes }
        return bytes
    }

    private func read(_ count: Int, from transport: LinkTransport) async -> [UInt8] {
        var bytes: [UInt8] = []
        for await part in transport.incoming {
            bytes += part
            if bytes.count >= count { break }
        }
        return bytes
    }

    @Test
    func hostAnswersThroughTheChannelAndAgainAfterABreak() async throws {
        let stand = try LinkStand()
        let host = DownloadHost()
        let (mac, _) = await stand.connectMac()
        let serving = Task { await host.serve(mac.transports) }
        defer { serving.cancel() }

        let (phone, socket) = await stand.connectPhone()
        let client = client()
        let first = try await phone.openChannel(to: stand.mac.publicKeys)
        #expect(try await client.connect(over: first).hostId == HostID(rawValue: "host"))
        #expect(try await download(3_000_000, with: client) == pattern(3_000_000))

        stand.relay.drop(socket, code: nil)
        #expect(await phone.ended() == .lost)
        #expect(await eventually { await client.state == .disconnected })
        #expect(first.end == .connectionEnded)
        await #expect(throws: HostError.offline) { try await download(1, with: client) }

        let (again, _) = await stand.connectPhone()
        try await client.connect(over: again.openChannel(to: stand.mac.publicKeys))
        #expect(try await download(100_000, with: client) == pattern(100_000))
        await client.disconnect()
    }

    @Test
    func slowPhoneIsOwedNoMoreThanTheWindow() async throws {
        let stand = try LinkStand()
        let (mac, _) = await stand.connectMac()
        let (phone, socket) = await stand.connectPhone()
        let ends = try await stand.openChannel(from: phone, to: mac)

        stand.relay.hold(socket)
        let answers = pattern(3 * 1024 * 1024)
        let sending = Task { try await ends.mac.send(answers) }
        let most = ChannelCore.window + 10 * 100
        #expect(await eventually { stand.relay.heldBytes(for: socket) > ChannelCore.window - ChannelMessage.mostBytes })
        #expect(stand.relay.heldBytes(for: socket) <= most)

        stand.relay.release(socket)
        try await sending.value
        #expect(await read(answers.count, from: ends.phone) == answers)
    }

    @Test
    func endOfTheConnectionLetsAWaitingSenderGo() async throws {
        let stand = try LinkStand()
        let (mac, _) = await stand.connectMac()
        let (phone, socket) = await stand.connectPhone()
        let ends = try await stand.openChannel(from: phone, to: mac)
        stand.relay.hold(socket)
        let sending = Task { try await ends.mac.send(pattern(3 * 1024 * 1024)) }
        #expect(await eventually { stand.relay.heldBytes(for: socket) > 0 })
        await mac.close()
        await #expect(throws: TransportClosed.self) { try await sending.value }
        #expect(ends.mac.end == .connectionEnded)
    }

    @Test
    func readingGoesOnWhileNothingCanBeWritten() async throws {
        let stand = try LinkStand()
        let (mac, socket) = await stand.connectMac()
        let (phone, _) = await stand.connectPhone()
        let ends = try await stand.openChannel(from: phone, to: mac)

        socket.takes.withLock { $0 = false }
        try await ends.mac.send([1])
        #expect(await eventually { socket.isStuck })
        let bytes = pattern(ChannelCore.window / 2)
        try await ends.phone.send(bytes)
        #expect(await read(bytes.count, from: ends.mac) == bytes)

        let closing = Task { await ends.mac.close() }
        await mac.close()
        await closing.value
        #expect(await mac.ended() == .closedHere)
    }

    enum Flood: CaseIterable, Sendable {
        case news, socket
    }

    @Test(arguments: Flood.allCases)
    func connectionEndsRatherThanKeepAFlood(_ flood: Flood) async throws {
        let stand = try LinkStand()
        let (mac, socket) = await stand.connectMac()
        switch flood {
        case .news:
            for _ in 0...InboxLimit.news / InboxLimit.ofEveryElement {
                stand.relay.lie(#"{"type":"presence","id":"phone","online":true}"#)
            }
        case .socket: stand.relay.overflow(socket)
        }
        #expect(await mac.ended() == .overloaded)
        for await _ in mac.news {}
        #expect(await eventually { !socket.isOpen })
    }

    @Test
    func channelNobodyReadsEndsAndTheConnectionStays() async throws {
        let stand = try LinkStand(burstBytes: 64 << 20)
        let (mac, _) = await stand.connectMac()
        let (phone, _) = await stand.connectPhone()
        let ends = try await stand.openChannel(from: phone, to: mac)
        let sending = Task { try await ends.phone.send([UInt8](repeating: 1, count: InboxLimit.channel + 1)) }
        #expect(await eventually { ends.mac.end == .overloaded })
        for await _ in ends.phone.incoming {}
        #expect(ends.phone.end == .closedThere)
        _ = await sending.result
        for await _ in ends.mac.incoming { Issue.record("What waited is still there") }

        let next = try await stand.openChannel(from: phone, to: mac)
        try await next.phone.send([2])
        #expect(await read(1, from: next.mac) == [2])
    }

    @Test
    func strangerIsNotLetIn() async throws {
        let stand = try LinkStand()
        let (phone, _) = await stand.connectPhone(as: try newIdentity())
        await #expect(throws: ChannelEnd.connectionEnded) {
            try await phone.openChannel(to: stand.mac.publicKeys)
        }
        #expect(await phone.ended() == .refused(.denied))
    }

    @Test
    func secondConnectionOfAPhoneTakesThePlaceOfTheFirst() async throws {
        let stand = try LinkStand()
        let (mac, _) = await stand.connectMac()
        let (first, _) = await stand.connectPhone()
        let old = try await stand.openChannel(from: first, to: mac)
        let (second, _) = await stand.connectPhone()
        #expect(await first.ended() == .refused(.replaced))
        #expect(old.phone.end == .connectionEnded)

        try await old.mac.send([1])
        #expect(old.mac.end == nil)
        let new = try await stand.openChannel(from: second, to: mac)
        #expect(old.mac.end == .replaced)
        await #expect(throws: TransportClosed.self) { try await old.mac.send([1]) }
        try await new.mac.send([2])
        #expect(await read(1, from: new.phone) == [2])
    }

    @Test
    func phoneLearnsThatTheMacCameBackWithoutItsChannel() async throws {
        let stand = try LinkStand()
        let (mac, _) = await stand.connectMac()
        let (phone, _) = await stand.connectPhone()
        let old = try await stand.openChannel(from: phone, to: mac)
        let (macAgain, _) = await stand.connectMac()
        #expect(await mac.ended() == .refused(.replaced))
        #expect(old.phone.end == nil)

        try await old.phone.send([1])
        for await _ in old.phone.incoming {}
        #expect(old.phone.end == .closedThere)
        let new = try await stand.openChannel(from: phone, to: macAgain)
        try await new.phone.send([2])
        #expect(await read(1, from: new.mac) == [2])
    }

    @Test
    func macGoneEndsItsChannel() async throws {
        let stand = try LinkStand()
        let (mac, socket) = await stand.connectMac()
        let (phone, _) = await stand.connectPhone()
        let ends = try await stand.openChannel(from: phone, to: mac)
        stand.relay.drop(socket, code: 4508)
        for await _ in ends.phone.incoming {}
        #expect(ends.phone.end == .peerOffline)
        #expect(await mac.ended() == .refused(.slow))
        #expect(await phone.end == nil)
    }

    @Test
    func closedTransportSendsWhatItWasGiven() async throws {
        let stand = try LinkStand()
        let (mac, _) = await stand.connectMac()
        let (phone, _) = await stand.connectPhone()
        let ends = try await stand.openChannel(from: phone, to: mac)
        let bytes = pattern(150_000)
        try await ends.phone.send(bytes)
        await ends.phone.close()
        #expect(ends.phone.end == .closedHere)
        await #expect(throws: TransportClosed.self) { try await ends.phone.send([1]) }
        #expect(await read(.max, from: ends.mac) == bytes)
        #expect(ends.mac.end == .closedThere)
    }

    @Test
    func smallWritesArriveInOrder() async throws {
        let stand = try LinkStand()
        let (mac, _) = await stand.connectMac()
        let (phone, _) = await stand.connectPhone()
        let ends = try await stand.openChannel(from: phone, to: mac)
        for byte in 0..<200 { try await ends.phone.send([UInt8(byte)]) }
        #expect(await read(200, from: ends.mac) == Array(0..<200))
    }

    @Test
    func cancelledOpeningEndsAtOnce() async throws {
        let stand = try LinkStand()
        let (phone, _) = await stand.connectPhone()
        #expect(await stand.isEntered(phone.news))
        let opening = Task { try await phone.openChannel(to: stand.mac.publicKeys) }
        opening.cancel()
        await #expect(throws: ChannelEnd.closedHere) { try await opening.value }
    }

    @Test
    func droppedConnectionClosesItsSocket() async throws {
        let stand = try LinkStand()
        let (mac, _) = await stand.connectMac()
        do {
            let (phone, _) = await stand.connectPhone()
            let ends = try await stand.openChannel(from: phone, to: mac)
            #expect(ends.phone.end == nil)
            for await item in mac.news {
                if case .presence(.phone, isOnline: true) = item { break }
            }
        }
        var isGone = false
        for await item in mac.news {
            if case .presence(.phone, isOnline: false) = item {
                isGone = true
                break
            }
        }
        #expect(isGone)
    }
}
