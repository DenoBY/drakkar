import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct DeviceRegistryTests {
    @Test func secondOfTwoDevicesHearsThatAnAskIsAnswered() async throws {
        let source = FakeAskSource()
        let mac = try await MacWithDevices(agent: .fake.beside(FakeHostAdapter(asks: source)))
        let iPhone = try await mac.client(of: try await mac.pair(try mac.phone()))
        let iPad = try await mac.client(of: try await mac.pair(try mac.phone("iPad Air", kind: .iPad)))
        #expect(try await mac.state.devices.map(\.kind) == [.iPhone, .iPad])
        _ = await mac.host.engine.receiveHook(
            AgentUnderTest.fake.request(.sessionStarted, session: "s", pane: "p")
        )
        let ask = PendingAsk(
            agent: .fake,
            seat: AgentSeat(pane: "p", session: "s"),
            receivedAt: Date(timeIntervalSince1970: 0),
            content: .permission(PendingAsk.Permission(tool: "Shell", subject: .command(PendingAsk.Text("ls")))),
            offers: [.allow, .deny]
        )
        let delivery = FakeAskDelivery()
        source.tell(ask, to: delivery)
        #expect(await eventually { try await iPad.client.pendingAsk(ask.id).id == ask.id })
        var told = await iPhone.client.events([.pendingAsks]).makeAsyncIterator()
        _ = try await told.next()
        #expect(try await iPad.client.call(.agentAnswerAsk, .init(id: ask.id, answer: .allow)) == .accepted)
        #expect(try await iPhone.client.call(.agentAnswerAsk, .init(id: ask.id, answer: .deny)) == .alreadyAnswered)
        #expect(delivery.answers == [.allow])
        func end() async throws -> PendingAskEnd? {
            while case .event(let event) = try await told.next() {
                if case .askClosed(let end) = event.body { return end }
            }
            return nil
        }
        #expect(try await end() == PendingAskEnd(place: "iPad Air", answer: .allow))

        for answersInTerminal in [false, true] {
            var next = ask
            next.id = UUID()
            let id = next.id
            source.tell(next, to: FakeAskDelivery())
            #expect(await eventually { try await mac.window.pendingAsk(id).id == id })
            if answersInTerminal {
                source.close(id)
            } else {
                #expect(try await mac.window.call(.agentAnswerAsk, .init(id: id, answer: .deny)) == .accepted)
            }
            #expect(try await end() == PendingAskEnd(place: "MacBook Pro", answer: answersInTerminal ? nil : .deny))
        }
    }

    private let cryptography = SwiftCryptography()

    private static var everyCall: [DeviceCall] {
        let id = UUID()
        return [
            .list, .begin, .connect(request: id), .cancel, .remove(device: "d"), .unlock, .setServers([]),
            .trust(server: "s"), .serverKeeps(server: "s", devices: []),
            .proveWindow(DeviceWindowClaim(hostId: HostID(rawValue: "h"), run: id, connection: id, challenge: "")),
        ]
    }

    @Test func onlyTheWindowReachesTheDevices() async throws {
        #expect(Self.everyCall.map(\.method) == DeviceCall.methods)
        let mac = try await MacWithDevices()
        let paired = try await mac.pair(try mac.phone())
        var others: [HostEngine.Peer] = [.socket, .device(HostEngine.DeviceID(rawValue: paired.id))]
        #if DEBUG
            others.append(.responder)
        #endif
        for peer in others {
            let client = try await MacWithDevices.client(of: mac.host, as: peer)
            for call in Self.everyCall {
                await #expect(throws: HostError.unauthorized, "\(call.method)") {
                    let _: JSONValue = try await client.devices(call)
                }
            }
            for topics: Set<EventTopic> in [[.devices], [.devices, .servers]] {
                await #expect(throws: HostError.unauthorized) {
                    _ = try await client.call(.eventsSubscribe, EventsSubscribeParams(topics: topics, since: nil))
                }
            }
        }
        #expect(try await mac.state.devices.count == 1)
    }

    @Test func machineThatPairsNobodyItselfHasNoSuchCallsAndNoServers() async throws {
        let server = InProcessHost(role: .server)
        let window = try await MacWithDevices.client(of: server, as: .window)
        for call in Self.everyCall {
            await #expect(throws: HostError.versionMismatch) { let _: JSONValue = try await window.devices(call) }
        }
        let device = try await MacWithDevices.client(
            of: server,
            as: .device(HostEngine.DeviceID(rawValue: "one"))
        )
        let answer = try await device.call(.eventsSubscribe, EventsSubscribeParams(topics: [.servers], since: nil))
        #expect(answer.snapshots?.map(\.payload) == [.null])
    }

    @Test func deviceLearnsTheServersOfItsMacAndTheirChanges() async throws {
        let mac = try await MacWithDevices()
        let servers = [try DeviceServer.new("dev-1"), try DeviceServer.new("dev-2")]
        try await mac.call(.setServers([servers[0]]))
        let paired = try await mac.pair(try mac.phone())
        let (_, client) = try await mac.client(of: paired)
        var news = await client.events([.servers]).makeAsyncIterator()
        guard case .snapshot(_, let snapshots) = try await news.next() else {
            Issue.record("no snapshot")
            return
        }
        func seen(_ server: DeviceServer) -> ServerOfMac {
            ServerOfMac(name: server.name, link: server.link, relay: server.relay)
        }
        #expect(try snapshots.first?.payload.decode([ServerOfMac].self) == [seen(servers[0])])
        try await mac.call(.setServers(servers))
        guard case .event(let event) = try await news.next() else {
            Issue.record("no event")
            return
        }
        #expect(event.body == .servers(servers.map(seen)))
        #expect(await eventually { try mac.relay(of: paired).servers?.map(\.hex) == servers.map(\.relay) })
        #expect(try mac.relay(of: paired).requests == ["servers", "servers"])
        _ = try await HostPower(client: client).status()
        try await mac.call(.setServers(servers))
        #expect(try mac.relay(of: paired).requests.count == 2)
    }

    @Test func listOfServersTheRelayWouldRefuseIsNotTaken() async throws {
        let mac = try await MacWithDevices()
        let (one, two) = (try DeviceServer.new("one"), try DeviceServer.new("two"))
        let bad: [[DeviceServer]] = [
            [one, one], [one, DeviceServer(id: "x", name: "x", link: two.link, relay: one.relay)],
            [one, DeviceServer(id: "x", name: "x", link: one.link, relay: two.relay)],
            [DeviceServer(id: "x", name: "x", link: "", relay: one.relay)],
            [DeviceServer(id: "x", name: "x", link: one.link, relay: one.relay.uppercased() + "0")],
            try (0...DeviceLimits.servers).map { try DeviceServer.new("\($0)") },
        ]
        for servers in bad {
            await #expect(throws: HostError.refused(.serversNotTaken)) { try await mac.call(.setServers(servers)) }
        }
        let paired = try await mac.pair(try mac.phone())
        // A server that names the device's key as its own must not cost the device its Mac.
        let hostile = DeviceServer(id: "x", name: "x", link: two.link, relay: paired.keys.phone.hex)
        try await mac.call(.setServers([one, hostile]))
        #expect(await eventually { try mac.relay(of: paired).servers?.map(\.hex) == [one.relay] })
        #expect(try mac.relay(of: paired).memberCount == 1)
        let macs = DeviceServer(id: "x", name: "x", link: two.link, relay: paired.keys.mac.hex)
        try await mac.call(.setServers([one, macs]))
        #expect(try await mac.pair(try mac.phone()).mac.servers.map(\.relay.hex) == [one.relay])
    }

    @Test func serverIsToldWhomToTrustUntilItKeepsTheListWithoutTheRemoved() async throws {
        let mac = try await MacWithDevices()
        let servers = [try DeviceServer.new("dev-1"), try DeviceServer.new("dev-2")]
        try await mac.call(.setServers(servers))
        await #expect(throws: HostError.refused(.noDeviceKeys)) {
            let _: DeviceTrust = try await mac.window.devices(.trust(server: "id-dev-1"))
        }
        let (one, two) = (try await mac.pair(try mac.phone("One")), try await mac.pair(try mac.phone("Two")))
        await #expect(throws: HostError.notFound) {
            let _: DeviceTrust = try await mac.window.devices(.trust(server: "id-other"))
        }
        let trust: DeviceTrust = try await mac.window.devices(.trust(server: "id-dev-1"))
        #expect(trust.owner == one.keys.owner.hex && trust.relay == one.keys.mac.hex)
        #expect(trust.devices.map(\.id) == [one.id, two.id] && trust.devices.map(\.name) == ["One", "Two"])
        #expect(trust.devices.map(\.link) == [one, two].map(\.phone.identity.publicKeys.link.hex))
        #expect(trust.devices.map(\.relay) == [one.keys.phone.hex, two.keys.phone.hex])

        try await mac.call(.remove(device: one.id))
        #expect(await mac.isState { $0.leaving.map(\.isRelayTold) == [true] })
        #expect(try await mac.call(.trust(server: "id-dev-1"), as: DeviceTrust.self).devices.map(\.id) == [two.id])
        // An answer to the list before the removal.
        try await mac.call(.serverKeeps(server: "id-dev-1", devices: [one.id, two.id]))
        #expect(try await mac.state.leaving.first?.untoldServers == ["dev-1", "dev-2"])
        try await mac.call(.serverKeeps(server: "id-dev-1", devices: [two.id]))
        #expect(try await mac.state.leaving.first?.untoldServers == ["dev-2"])
        try await mac.call(.setServers([servers[0]]))
        #expect(try await mac.state.leaving.isEmpty)
    }

    @Test func nextDeviceDoesNotMeetTheServersOfTheOnesBefore() async throws {
        let mac = try await MacWithDevices()
        try await mac.call(.setServers([try DeviceServer.new("dev-1")]))
        let paired = try await mac.pair(try mac.phone())
        #expect(paired.mac.servers.count == 1)
        try await mac.call(.remove(device: paired.id))
        #expect(try await mac.state.delivery?.servers.count == 1)
        try await mac.call(.serverKeeps(server: "id-dev-1", devices: []))
        #expect(await mac.isState { $0 == DevicesState() })
        let next = try await mac.pair(try mac.phone())
        #expect(next.mac.servers.isEmpty)
        #expect(await mac.isState { $0.delivery?.owner == next.keys.owner.hex && $0.delivery?.servers.isEmpty == true })
    }

    @Test func macWhoseKeysAreRefusedQuitsWithoutAWait() async throws {
        let folder = try TempFolder()
        let first = try await MacWithDevices(folder: folder.url)
        _ = try await first.pair(try first.phone())
        await first.host.engine.stop()
        first.keys.refuse("no")
        let mac = try await first.restarted(in: folder.url)
        #expect(await mac.isState { $0.trouble == .keysRefused(reason: "no") })
        await mac.host.engine.stop()
        #expect(!mac.platform.errors.contains { $0.contains("was cancelled after") })
    }

    @Test func windowProvesItselfWithTheKeyTheDevicesKnow() async throws {
        let mac = try await MacWithDevices()
        let paired = try await mac.pair(try mac.phone())
        let claim = DeviceWindowClaim(
            hostId: HostID(rawValue: "server"),
            run: UUID(),
            connection: UUID(),
            challenge: String(repeating: "ab", count: 32)
        )
        let signed: DeviceSignature = try await mac.window.devices(.proveWindow(claim))
        let proof = WindowProof(
            hostId: "server",
            run: claim.run,
            connection: claim.connection,
            challenge: try #require(Challenge(hex: claim.challenge))
        )
        let signature = try #require(Signature(hex: signed.signature))
        #expect(proof.isGenuine(signature, by: paired.mac.owner, cryptography: cryptography))
    }

    @Test func lastSeenIsKeptAtMostOnceAMinute() async throws {
        let folder = try TempFolder()
        let mac = try await MacWithDevices(folder: folder.url)
        let paired = try await mac.pair(try mac.phone())
        #expect(await eventually { try mac.relay(of: paired).memberCount == 1 })
        func kept() throws -> Timestamp? {
            DeviceBookFile(folder: folder.url, log: .silent).read()?.pairs.first?.lastSeen
        }
        let (connection, _) = try await mac.client(of: paired)
        await connection.close()
        #expect(await mac.isState { $0.devices.first?.isConnected == false && $0.devices.first?.lastSeen != nil })
        #expect(try kept() == nil)
        #expect(await eventually { mac.pauses.durations.last == .seconds(60) })
        mac.pauses.endLast()
        #expect(await eventually { try kept() != nil })
        let first = try #require(try kept())
        mac.clock.advance(by: .seconds(61))
        mac.dates.move(by: 61)
        let (_, _) = try await mac.client(of: paired)
        #expect(await eventually { try #require(try kept()) > first })
    }

    #if DEBUG
        @Test func agentWaitsForADeviceThatIsAwayUntilItIsRemoved() async throws {
            let source = FakeAskSource()
            let mac = try await MacWithDevices(agent: .fake.beside(FakeHostAdapter(asks: source)))
            _ = await mac.host.engine.receiveHook(AgentUnderTest.fake.request(.sessionStarted, session: "s", pane: "p"))
            #expect(source.answerable.last == false)
            let link = try await mac.begin()
            let phone = try mac.phone()
            async let answer = phone.pair(with: link)
            let request = try await mac.request(of: phone)
            #expect(source.answerable.last == false)
            try await mac.call(.connect(request: request))
            #expect(source.answerable.last == true)
            let given = try await answer.get()
            let paired = MacWithDevices.Paired(phone: phone, mac: given, link: link, keys: phone.keys(with: given))

            func ask() -> PendingAsk {
                PendingAsk(
                    agent: .fake,
                    seat: AgentSeat(pane: "p", session: "s"),
                    receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    content: .permission(
                        PendingAsk.Permission(tool: "Shell", subject: .command(PendingAsk.Text("ls")))
                    ),
                    offers: [.allow, .deny]
                )
            }
            let (first, second) = (ask(), ask())
            let deliveries = [FakeAskDelivery(), FakeAskDelivery()]
            source.tell(first, to: deliveries[0])
            let (connection, client) = try await mac.client(of: paired)
            let params = PendingAskAnswerParams(id: first.id, answer: .allow)
            #expect(
                await eventually { try await client.pendingAsk(first.id).id == first.id }
            )
            #expect(try await client.call(.agentAnswerAsk, params) == .accepted)
            #expect(deliveries[0].answers == [.allow])

            await connection.close()
            #expect(await mac.isState { $0.devices.first?.isConnected == false })
            #expect(source.answerable.last == true)
            source.tell(second, to: deliveries[1])
            let window = mac.window
            #expect(
                await eventually {
                    let answer = try await window.call(
                        .eventsSubscribe,
                        EventsSubscribeParams(topics: [.pendingAsks], since: nil)
                    )
                    return try answer.snapshots?.first?.payload.decode([PendingAsk].self).map(\.id) == [second.id]
                }
            )
            #expect(deliveries[1].releases == 0)
            try await mac.call(.remove(device: paired.id))
            #expect(source.answerable.last == false)
            #expect(await eventually { deliveries[1].releases == 1 })
        }
    #endif
}
