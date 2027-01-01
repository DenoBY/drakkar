import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct ServerWindowProofTests {
    private let mac: MacWithDevices
    private let server: ServerWithDevices

    init() async throws {
        mac = try await MacWithDevices()
        server = try ServerWithDevices()
        _ = try await mac.pair(try mac.phone())
        _ = try await server.command("--owner", try await mac.owner)
    }

    private func isProven(_ window: HostClient) async throws -> Bool {
        do {
            _ = try await HostServerDevices(client: window).challenge()
            return false
        } catch HostError.unauthorized {
            return true
        }
    }

    private func signature(_ claim: DeviceWindowClaim, by mac: MacWithDevices? = nil) async throws -> String {
        try await (mac ?? self.mac).window.devices(.proveWindow(claim), as: DeviceSignature.self).signature
    }

    @Test func windowOfATrustedMacProvesItselfUntilItsConnectionEnds() async throws {
        let (window, other) = (try await server.window(), try await server.window())
        #expect(try await isProven(window) == false)
        try await server.prove(window, by: mac)
        #expect(try await isProven(window))
        #expect(try await isProven(other) == false)
        await window.disconnect()
        try await window.connect(over: await server.host.engine.connectInMemory(as: .socket))
        #expect(try await isProven(window) == false)
    }

    enum Wrong: CaseIterable, Sendable {
        case host, run, connection, ownConnection, challenge, signature, owner, stranger
    }

    @Test(arguments: Wrong.allCases)
    func proofForAnythingElseIsRefusedAndTakesTheChallengeWithIt(_ wrong: Wrong) async throws {
        let (window, other) = (try await server.window(), try await server.window())
        let calls = HostServerDevices(client: window)
        let given = try await calls.challenge()
        let right = try await server.claim(of: window, given)
        let others = try await HostServerDevices(client: other).challenge()
        func claim(
            host: HostID? = nil,
            run: UUID? = nil,
            connection: UUID? = nil,
            challenge: String? = nil
        ) -> DeviceWindowClaim {
            DeviceWindowClaim(
                hostId: host ?? right.hostId,
                run: run ?? right.run,
                connection: connection ?? right.connection,
                challenge: challenge ?? right.challenge
            )
        }
        var owner = try await mac.owner
        let signed: String
        switch wrong {
        case .host: signed = try await signature(claim(host: HostID(rawValue: "other")))
        case .run: signed = try await signature(claim(run: UUID()))
        case .connection: signed = try await signature(claim(connection: others.connection))
        case .ownConnection: signed = try await signature(claim(connection: window.connectionID))
        case .challenge: signed = try await signature(claim(challenge: others.challenge))
        case .signature: signed = String(repeating: "00", count: 64)
        case .owner:
            signed = try await signature(right)
            owner = String(repeating: "07", count: 32)
        case .stranger:
            let stranger = try await MacWithDevices()
            _ = try await stranger.pair(try stranger.phone())
            owner = try await stranger.owner
            signed = try await signature(right, by: stranger)
        }
        await #expect(throws: HostError.unauthorized) { try await calls.prove(owner: owner, signature: signed) }
        await #expect(throws: HostError.unauthorized) {
            try await calls.prove(owner: try await mac.owner, signature: try await signature(right))
        }
        #expect(try await isProven(window) == false)
        #expect(try await isProven(other) == false)
    }

    @Test func challengeServesOneConnectionAndNoneIsNoProof() async throws {
        let (window, other) = (try await server.window(), try await server.window())
        let owner = try await mac.owner
        let given = try await HostServerDevices(client: window).challenge()
        let signed = try await signature(try await server.claim(of: window, given))
        await #expect(throws: HostError.unauthorized) {
            try await HostServerDevices(client: other).prove(owner: owner, signature: signed)
        }
        try await HostServerDevices(client: window).prove(owner: owner, signature: signed)
        let again = try await server.window()
        _ = try await HostServerDevices(client: again).challenge()
        await #expect(throws: HostError.unauthorized) {
            try await HostServerDevices(client: again).prove(owner: owner, signature: signed)
        }
    }

    @Test func clientThatNamesTheConnectionOfAnotherGainsNothing() async throws {
        let window = try await server.window()
        let given = try await HostServerDevices(client: window).challenge()
        let signed = try await signature(try await server.claim(of: window, given))
        let owner = try await mac.owner
        let transport = await server.host.engine.connectInMemory(as: .socket)
        let connection = FrameConnection(transport: transport, role: .client, configuration: .inMemory)
        await connection.start()
        var messages = connection.rpcMessages.makeAsyncIterator()
        func call(_ id: Int64, _ method: String, _ params: some Codable & Sendable) async throws -> String {
            let request = RPCRequest(id: RequestID(rawValue: id), method: method, params: params)
            try connection.sendRPC(try RPCCoding.encode(request))
            let answer = try #require(await messages.next())
            return try #require(String(bytes: answer, encoding: .utf8))
        }
        let hello = InitializeParams(
            protocolVersion: ProtocolVersion.current,
            build: "device",
            client: ClientInfo(kind: .mac, id: "agent", name: "agent"),
            capabilities: [],
            connection: given.connection
        )
        #expect(try await call(1, RPCMethod.initialize.name, hello).contains("hostId"))
        let own = try await call(2, "devices.challenge", ServerDeviceCall.challenge)
        #expect(!own.contains(given.connection.uuidString) && !own.contains(given.challenge))
        let proof = ServerDeviceCall.prove(owner: owner, signature: signed)
        #expect(try await call(3, "devices.prove", proof).contains("unauthorized"))
        await connection.close()
    }

    @Test func forgottenMacIsPutOutAtOnceAndProvesNothing() async throws {
        let window = try await server.window()
        try await server.prove(window, by: mac)
        let other = try await server.window()
        let owner = try await mac.owner
        let given = try await HostServerDevices(client: other).challenge()
        let signed = try await signature(try await server.claim(of: other, given))
        _ = try await server.command("--forget", owner)
        await #expect(throws: HostError.unauthorized) {
            try await HostServerDevices(client: other).prove(owner: owner, signature: signed)
        }
        #expect(await eventually { await window.state == .disconnected })
        _ = try await HostPower(client: other).status()
    }

    @Test func onAMacNobodyProvesAnything() async throws {
        for peer: HostEngine.Peer in [.window, .socket, .provenWindow(try .init(hexOf: await mac.owner))] {
            let client = try await MacWithDevices.client(of: mac.host, as: peer)
            let calls = HostServerDevices(client: client)
            await #expect(throws: HostError.self) { try await calls.challenge() }
            await #expect(throws: HostError.self) { try await calls.prove(owner: "", signature: "") }
            await #expect(throws: HostError.self) {
                try await calls.sync(DeviceTrust(relay: "", owner: "", devices: []))
            }
        }
    }

    #if DEBUG
        @Test func provenWindowAnswersTheAsksOfTheServersAgentsAndASocketOnlyReturnsThem() async throws {
            let source = FakeAskSource()
            let network = FakeRelayNetwork()
            let mac = try await MacWithDevices(network: network)
            let server = try ServerWithDevices(
                network: network,
                agent: .fake.beside(FakeHostAdapter(asks: source))
            )
            let paired = try await mac.pair(try mac.phone())
            _ = await server.host.engine.receiveHook(
                AgentUnderTest.fake.request(.sessionStarted, session: "s", pane: "p")
            )
            #expect(source.answerable.last == false)
            let (known, window) = try await server.given(by: mac)
            #expect(await eventually { source.answerable.last == true })
            #expect(await server.host.engine.connectedDevices.isEmpty)

            func ask() async throws -> (id: UUID, delivery: FakeAskDelivery) {
                let ask = PendingAsk(
                    agent: .fake,
                    seat: AgentSeat(pane: "p", session: "s"),
                    receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    content: .permission(
                        PendingAsk.Permission(tool: "Shell", subject: .command(PendingAsk.Text("ls")))
                    ),
                    offers: [.allow, .deny]
                )
                let delivery = FakeAskDelivery()
                source.tell(ask, to: delivery)
                #expect(await eventually { try await window.pendingAsk(ask.id).id == ask.id })
                return (ask.id, delivery)
            }
            let socket = try await server.window()
            var told = await socket.events([.pendingAsks]).makeAsyncIterator()
            _ = try await told.next()
            func end() async throws -> PendingAskEnd? {
                while case .event(let event) = try await told.next() {
                    if case .askClosed(let end) = event.body { return end }
                }
                return nil
            }
            let first = try await ask()
            let allowed = PendingAskAnswerParams(id: first.id, answer: .allow)
            await #expect(throws: HostError.unauthorized) { try await socket.call(.agentAnswerAsk, allowed) }
            #expect(first.delivery.answers.isEmpty && first.delivery.releases == 0)
            #expect(try await window.call(.agentAnswerAsk, allowed) == .accepted)
            #expect(first.delivery.answers == [.allow])
            #expect(try await end() == PendingAskEnd(place: "Device", answer: .allow))

            let second = try await ask()
            _ = try await socket.call(.agentReturnAsk, PendingAskParams(id: second.id))
            #expect(await eventually { second.delivery.releases == 1 })
            #expect(second.delivery.answers.isEmpty)
            #expect(try await end() == nil)

            let third = try await ask()
            #expect(await eventually { try await server.isIn(paired) })
            let device = try await paired.call(known, on: try await paired.phone.enter(paired.mac))
            #expect(
                try await device.call(.agentAnswerAsk, PendingAskAnswerParams(id: third.id, answer: .deny)) == .accepted
            )
            #expect(third.delivery.answers == [.deny])
            #expect(try await end() == PendingAskEnd(place: "iPhone 17", answer: .deny))

            try await mac.call(.remove(device: paired.id))
            try await server.sync(known, of: mac, over: window)
            #expect(await eventually { source.answerable.last == false })
        }
    #endif
}

extension SigningPublicKey {
    init(hexOf text: String) throws {
        self = try #require(SigningPublicKey(hex: text))
    }
}

extension HostClient {
    func devices<Answer: Codable & Sendable>(_ call: DeviceCall, as _: Answer.Type) async throws -> Answer {
        try await devices(call)
    }
}
