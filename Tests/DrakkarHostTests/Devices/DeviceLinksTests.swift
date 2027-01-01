import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct DeviceLinksTests {
    private struct Stand {
        let network: FakeRelayNetwork
        let pairs: FakeDevicePairs
        let pauses = HeldPausesOfLinks()
        let platform: RecordingPlatform
        let host: InProcessHost
        let clock = HandClock()

        init(
            _ pairs: [DevicePair],
            on network: FakeRelayNetwork,
            role: HostEngine.Role = .userMac,
            proxy: @escaping ConnectionProxySource = { nil }
        ) {
            self.network = network
            self.pairs = FakeDevicePairs(pairs)
            platform = RecordingPlatform(relay: network)
            var seams = DeviceLinkSeams()
            seams.address = RelayAddress(host: FakeRelay.address)
            seams.random = { 1 }
            seams.now = { [clock] in clock.now }
            seams.pause = { [pauses] in await pauses.pause($0) }
            host = InProcessHost(
                role: role,
                platform: platform,
                liveSessions: { AsyncStream { _ in } },
                devices: DeviceParts(pairs: self.pairs, proxy: proxy),
                deviceSeams: seams
            )
        }

        func isEntered(_ times: Int = 1) async -> Bool {
            await eventually { pairs.news.count { if case .entered = $0 { true } else { false } } >= times }
        }

        func connect(_ device: DeviceStand) async throws -> (phone: PhoneRelayConnection, client: HostClient) {
            let relay = try #require(network.relay(of: device))
            let phone = await device.phone(over: relay.connect(), address: FakeRelay.address)
            let client = DeviceStand.client()
            try await client.connect(over: try await device.openChannel(on: phone))
            return (phone, client)
        }

        func connectOnceEntered(_ device: DeviceStand) async throws -> (phone: PhoneRelayConnection, client: HostClient)
        {
            #expect(await isEntered())
            return try await connect(device)
        }

        func devices() async -> Int { await host.engine.connectionCount }
    }

    @Test(arguments: [HostEngine.Role.userMac, .server])
    func machineWithoutAPairOpensNoSocket(role: HostEngine.Role) async throws {
        let device = try DeviceStand()
        let stand = Stand([], on: FakeRelayNetwork(device), role: role)
        #expect(await eventually { stand.pairs.isRead })
        stand.network.change()
        stand.pairs.set([])
        await stand.host.engine.stop()
        #expect(stand.network.dials.isEmpty)
        #expect(stand.network.listenerCount == 0)
    }

    @Test(arguments: [HostEngine.Role.userMac, .server])
    func pairThatCameGetsAConnectionAndItsCalls(role: HostEngine.Role) async throws {
        let device = try DeviceStand()
        let stand = Stand([], on: FakeRelayNetwork(device), role: role)
        stand.pairs.set([device.pair])
        #expect(await stand.isEntered())
        #expect(stand.network.dials.map(\.address.host) == [FakeRelay.address])

        let (_, client) = try await stand.connect(device)
        _ = try await HostPower(client: client).status()
        await #expect(throws: HostError.unauthorized) {
            _ = try await client.call(RPCMethod<Empty, Empty>("terminal.open", changesState: false), Empty())
        }
        #expect(await eventually { await stand.devices() == 1 })
    }

    enum Ending: Sendable {
        case closed(UInt16?)
        case failed(RelayDialFailure)
    }

    private static let endings: [(ending: Ending, pause: Duration?)] = [
        (.closed(nil), .seconds(2)), (.closed(4508), .seconds(2)), (.closed(4401), .seconds(900)),
        (.closed(4429), .seconds(90)), (.closed(4409), nil), (.closed(4410), nil),
        (.failed(.unreachable), .seconds(2)), (.failed(.noRootCertificates), .seconds(2)),
        (.failed(.notUpgraded(status: 429, retryAfter: .seconds(8))), .seconds(12)),
    ]

    @Test(arguments: endings)
    func whatComesAfterAnEnd(ending: Ending, pause: Duration?) async throws {
        let device = try DeviceStand()
        let network = FakeRelayNetwork(device)
        if case .failed(let failure) = ending { network.fail(failure) }
        let stand = Stand([device.pair], on: network)
        if case .closed(let code) = ending {
            #expect(await stand.isEntered())
            let socket = try #require(network.sockets(of: device).first)
            try #require(network.relay(of: device)).drop(socket, code: code)
            #expect(await eventually { !socket.isOpen })
        }
        if let pause {
            #expect(await eventually { stand.pauses.durations == [pause] })
            #expect(network.dials.count == 1)
            stand.pauses.endLast()
        } else {
            for _ in 0..<50 { await Task.yield() }
            #expect(stand.pauses.durations.isEmpty && network.dials.count == 1)
            #expect(
                await eventually {
                    network.change()
                    return network.dials.count == 2
                }
            )
        }
        #expect(await stand.isEntered(network.sockets(of: device).count))
        #expect(await eventually { network.dials.count == 2 })
    }

    @Test func pauseGrowsUntilAConnectionLivedAMinute() async throws {
        let device = try DeviceStand()
        let network = FakeRelayNetwork(device)
        network.fail(.unreachable, .timedOut)
        let stand = Stand([device.pair], on: network)
        for count in 1...2 {
            #expect(await eventually { stand.pauses.durations.count == count })
            stand.pauses.endLast()
        }
        #expect(await stand.isEntered())
        stand.clock.advance(by: .seconds(60))
        try #require(network.relay(of: device)).drop(try #require(network.sockets(of: device).first), code: nil)
        #expect(await eventually { stand.pauses.durations == [.seconds(2), .seconds(2), .seconds(2)] })
    }

    @Test func networkThatChangedEndsThePause() async throws {
        let device = try DeviceStand()
        let network = FakeRelayNetwork(device)
        network.fail(.notUpgraded(status: 429, retryAfter: .seconds(600)))
        let stand = Stand([device.pair], on: network)
        #expect(await eventually { stand.pauses.durations.count == 1 })
        network.change()
        #expect(await stand.isEntered())
        #expect(network.dials.count == 2 && stand.pauses.durations.count == 1)
    }

    @Test func networkThatChangedChecksALiveConnectionAndLeavesIt() async throws {
        let device = try DeviceStand()
        let stand = Stand([device.pair], on: FakeRelayNetwork(device))
        let (_, client) = try await stand.connectOnceEntered(device)
        let socket = try #require(stand.network.sockets(of: device).first)
        stand.network.change()
        #expect(await eventually { socket.checkCount == 1 })
        _ = try await HostPower(client: client).status()
        #expect(socket.isOpen && stand.network.dials.count == 1)
    }

    @Test func connectionThatDiesOfACheckIsOpenedAgainWithoutAPause() async throws {
        let device = try DeviceStand()
        let stand = Stand([device.pair], on: FakeRelayNetwork(device))
        #expect(await stand.isEntered())
        let socket = try #require(stand.network.sockets(of: device).first)
        stand.network.change()
        #expect(await eventually { socket.patienceOfChecks == [.seconds(3)] })
        stand.clock.advance(by: .seconds(3))
        try #require(stand.network.relay(of: device)).drop(socket, code: nil)
        #expect(await stand.isEntered(2))
        #expect(stand.pauses.durations.isEmpty)
    }

    enum LaterEnd: CaseIterable, Sendable {
        case longAfterTheCheck, refusal, secondAfterOneCheck
    }

    @Test(arguments: LaterEnd.allCases)
    func otherEndsWaitTheirTurnAfterACheck(end: LaterEnd) async throws {
        let device = try DeviceStand()
        let stand = Stand([device.pair], on: FakeRelayNetwork(device))
        #expect(await stand.isEntered())
        let relay = try #require(stand.network.relay(of: device))
        let socket = try #require(stand.network.sockets(of: device).first)
        stand.network.change()
        #expect(await eventually { socket.checkCount == 1 })
        switch end {
        case .longAfterTheCheck:
            stand.clock.advance(by: .seconds(6))
            relay.drop(socket, code: nil)
        case .refusal: relay.drop(socket, code: 4503)
        case .secondAfterOneCheck:
            relay.drop(socket, code: nil)
            #expect(await stand.isEntered(2))
            relay.drop(try #require(stand.network.sockets(of: device).last), code: nil)
        }
        #expect(await eventually { stand.pauses.durations.count == 1 })
    }

    enum Moment: CaseIterable, Sendable {
        case dial, lateDial, pause, handshake, channel
    }

    @Test(arguments: Moment.allCases, [true, false])
    func pairThatWentLeavesNothing(at moment: Moment, byStop: Bool) async throws {
        let device = try DeviceStand()
        let gate = Latch(isOpen: moment != .dial && moment != .lateDial, endsOnCancellation: moment != .lateDial)
        let network = FakeRelayNetwork(device, gate: gate)
        if moment == .pause || moment == .dial { network.fail(.unreachable) }
        let stand = Stand([device.pair], on: network)
        var client: HostClient?
        let other = DeviceStand.client()
        switch moment {
        case .dial, .lateDial: #expect(await eventually { network.dials.count == 1 })
        case .pause: #expect(await eventually { stand.pauses.durations.count == 1 })
        case .handshake:
            #expect(await stand.isEntered())
            let relay = try #require(network.relay(of: device))
            _ = await device.phone(over: relay.connect(), address: FakeRelay.address)
        case .channel:
            client = try await stand.connectOnceEntered(device).client
            // Not over the relay, so only the engine can end it.
            try await other.connect(over: await stand.host.engine.connectInMemory(as: .device(device.pair.device)))
        }

        let stopping = byStop ? Task { await stand.host.engine.stop() } : nil
        if !byStop { stand.pairs.set([]) }
        if moment == .lateDial {
            for _ in 0..<50 { await Task.yield() }
            gate.open()
            #expect(await eventually { network.sockets(of: device).count == 1 })
        }
        #expect(await eventually { network.sockets(of: device).allSatisfy { !$0.isOpen } })
        if let client { #expect(await eventually { await client.state == .disconnected }) }
        #expect(await eventually { await stand.devices() == 0 })
        await stopping?.value
        #expect(await eventually { network.listenerCount == 0 })
        network.change()
        for _ in 0..<50 { await Task.yield() }
        #expect(network.dials.count == 1)
    }

    @Test func pairsDoNotKnowOfEachOther() async throws {
        let (first, second) = (try DeviceStand("first"), try DeviceStand("second"))
        let network = FakeRelayNetwork(first, second)
        let stand = Stand([first.pair, second.pair], on: network)
        #expect(await stand.isEntered(2))
        let (_, one) = try await stand.connect(first)
        let (_, other) = try await stand.connect(second)
        stand.pairs.set([second.pair])
        #expect(await eventually { await one.state == .disconnected })
        _ = try await HostPower(client: other).status()
        #expect(network.dials.count == 2)
    }

    @Test func deviceWithNewKeysConnectsAnew() async throws {
        let (old, new) = (try DeviceStand(), try DeviceStand())
        let network = FakeRelayNetwork(old, new)
        let stand = Stand([old.pair], on: network)
        let (_, client) = try await stand.connectOnceEntered(old)
        stand.pairs.set([new.pair])
        #expect(await eventually { await client.state == .disconnected })
        #expect(await stand.isEntered(2))
        #expect(network.dials.map(\.room) == [.pair(old.pair.room), .pair(new.pair.room)])
        #expect(network.sockets(of: old).allSatisfy { !$0.isOpen })
    }

    @Test func newChannelOfADeviceTakesThePlaceOfItsClient() async throws {
        let device = try DeviceStand()
        let stand = Stand([device.pair], on: FakeRelayNetwork(device))
        let (_, old) = try await stand.connectOnceEntered(device)
        let (_, new) = try await stand.connect(device)
        #expect(await eventually { await old.state == .disconnected })
        #expect(await eventually { await stand.devices() == 1 })
        _ = try await HostPower(client: new).status()
        #expect(stand.network.dials.count == 1)
    }

    @Test func proxyIsTheOneOfTheMoment() async throws {
        let device = try DeviceStand()
        let network = FakeRelayNetwork(device)
        network.fail(.unreachable)
        let port = Atomic(1)
        let stand = Stand([device.pair], on: network) {
            AgentProxy(address: "http://proxy:\(port.add(1, ordering: .relaxed).oldValue)")
        }
        #expect(await eventually { stand.pauses.durations.count == 1 })
        stand.pauses.endLast()
        #expect(await stand.isEntered())
        #expect(network.dials.map(\.proxy?.address) == ["http://proxy:1", "http://proxy:2"])
    }

    @Test func listOfServersNobodySentDoesNotReachTheSource() async throws {
        let device = try DeviceStand()
        let stand = Stand([device.pair], on: FakeRelayNetwork(device))
        #expect(await eventually { stand.pairs.news.contains(.servers([])) })
        let relay = try #require(stand.network.relay(of: device))
        for _ in 0..<3 { relay.lie(#"{"type":"servers","keys":["\#(device.keys.phone.hex)"]}"#) }
        _ = try await stand.connect(device)
        #expect(await eventually { stand.pairs.news.contains(.presence(.phone, isOnline: true)) })
        #expect(stand.pairs.news.count { if case .servers = $0 { true } else { false } } == 1)
        #expect(stand.platform.errors.count { $0.contains("another list") } == 1)
    }

    @Test func pairSaidToBeClosedIsToldOnceAndTheConnectionStartsAnew() async throws {
        let device = try DeviceStand()
        let stand = Stand([device.pair], on: FakeRelayNetwork(device))
        #expect(await stand.isEntered())
        let relay = try #require(stand.network.relay(of: device))
        let signature = try #require(Signature(Array(repeating: 7, count: 64)))
        let closure = PairClosure(way: .left, signature: signature, keys: device.keys)
        func closures() -> Int { stand.pairs.news.count { $0 == .closed(closure) } }
        for count in 1...2 {
            for _ in 0..<3 { relay.lie(FakeRelay.text(of: closure)) }
            #expect(await eventually { stand.pauses.durations.count == count })
            #expect(closures() == count)
            #expect(stand.network.sockets(of: device).allSatisfy { !$0.isOpen })
            stand.pauses.endLast()
            #expect(await stand.isEntered(count + 1))
        }
        #expect(stand.pauses.durations == [.seconds(2), .seconds(2)])
        _ = try await HostPower(client: try await stand.connect(device).client).status()
    }

    @Test func sameFailureIsLoggedOnceUntilAConnection() async throws {
        let device = try DeviceStand()
        let network = FakeRelayNetwork(device)
        network.fail(.noRootCertificates, .noRootCertificates, .proxyRefused(status: 407))
        let stand = Stand([device.pair], on: network)
        for count in 1...3 {
            #expect(await eventually { stand.pauses.durations.count == count })
            stand.pauses.endLast()
        }
        #expect(await stand.isEntered())
        #expect(stand.platform.errors.filter { $0.contains("relay") }.count == 2)
    }

    @Test func disconnectEndsEveryClientOfTheDeviceAndNoOther() async throws {
        let host = InProcessHost()
        func client(_ peer: HostEngine.Peer) async throws -> HostClient {
            let client = DeviceStand.client()
            try await client.connect(over: await host.engine.connectInMemory(as: peer))
            return client
        }
        let device = HostEngine.DeviceID(rawValue: "one")
        let gone = [try await client(.device(device)), try await client(.device(device))]
        let left = [
            try await client(.window), try await client(.socket),
            try await client(.device(HostEngine.DeviceID(rawValue: "other"))),
        ]
        await host.engine.disconnect(device)
        for client in gone { #expect(await eventually { await client.state == .disconnected }) }
        for client in left { _ = try await HostPower(client: client).status() }
    }

    @Test func requestAlreadyReadIsNotRunOnceItsDeviceIsGone() async throws {
        let host = InProcessHost()
        let device = HostEngine.DeviceID(rawValue: "one")
        let connection = FrameConnection(
            transport: await host.engine.connectInMemory(as: .device(device)),
            role: .client
        )
        await connection.start()
        let count = 2000
        let connections = await host.engine.connectionCount
        for id in 1...count {
            try connection.sendRPC(
                try RPCCoding.encode(
                    RPCRequest(id: RequestID(rawValue: Int64(id)), method: "power.status", params: PowerCall.status)
                )
            )
        }
        await host.engine.disconnect(device)
        #expect(await host.engine.connectionCount == connections - 1)
        var answers = 0
        for await _ in connection.rpcMessages { answers += 1 }
        #expect(answers < count)
    }

    #if DEBUG
        @Test func deviceAnswersAnAskOfAnAgent() async throws {
            let device = try DeviceStand()
            let network = FakeRelayNetwork(device)
            let source = FakeAskSource()
            var seams = DeviceLinkSeams()
            seams.address = RelayAddress(host: FakeRelay.address)
            let host = InProcessHost(
                platform: RecordingPlatform(relay: network),
                agent: .fake.beside(FakeHostAdapter(asks: source)),
                liveSessions: { AsyncStream { _ in } },
                devices: DeviceParts(pairs: FakeDevicePairs([device.pair]), proxy: { nil }),
                deviceSeams: seams
            )
            _ = await host.engine.receiveHook(AgentUnderTest.fake.request(.sessionStarted, session: "s", pane: "p"))
            let relay = try #require(network.relay(of: device))
            let phone = await device.phone(over: relay.connect(), address: FakeRelay.address)
            for await news in phone.news {
                if case .presence(.machine, isOnline: true) = news { break }
                if case .entered(let welcome) = news, !welcome.online.isEmpty { break }
            }
            let client = DeviceStand.client()
            try await client.connect(over: try await device.openChannel(on: phone))
            #expect(await eventually { source.answerable.last == true })
            let ask = PendingAsk(
                agent: .fake,
                seat: AgentSeat(pane: "p", session: "s"),
                receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
                content: .permission(PendingAsk.Permission(tool: "Shell", subject: .command(PendingAsk.Text("ls")))),
                offers: [.allow, .deny]
            )
            let delivery = FakeAskDelivery()
            source.tell(ask, to: delivery)
            var seen: PendingAsk?
            for try await news in await client.events([.pendingAsks]) {
                switch news {
                case .event(let event): if case .askAppeared(let ask) = event.body { seen = ask }
                case .snapshot(_, let snapshots): seen = try snapshots.first?.payload.decode([PendingAsk].self).first
                }
                if seen != nil { break }
            }
            #expect(seen?.id == ask.id)
            let answer = PendingAskAnswerParams(id: ask.id, answer: .allow)
            #expect(try await client.call(.agentAnswerAsk, answer) == .accepted)
            #expect(delivery.answers == [.allow])
        }
    #endif
}
