import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct DeviceRemovalTests {
    private let cryptography = SwiftCryptography()

    @Test func removedDeviceIsCutOffForGood() async throws {
        let mac = try await MacWithDevices()
        let paired = try await mac.pair(try mac.phone())
        let (connection, client) = try await mac.client(of: paired)
        try await mac.call(.remove(device: paired.id))
        #expect(await mac.host.engine.connectedDevices.isEmpty)
        #expect(await eventually { await client.state == .disconnected })
        #expect(await eventually { await connection.end == .refused(.closed) })
        #expect(await mac.isState { $0 == DevicesState() })
        let relay = try mac.relay(of: paired)
        #expect(relay.closure?.way == .removed && relay.requests.suffix(2) == ["servers", "remove"])
        #expect(try await mac.refusal(of: paired) == .refused(.closed))
        let late = DeviceStand.client()
        let peer = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: paired.id))
        await #expect(throws: (any Error).self) {
            try await late.connect(over: await mac.host.engine.connectInMemory(as: peer))
        }
        await #expect(throws: HostError.notFound) { try await mac.call(.remove(device: paired.id)) }
    }

    @Test func agentThatWaitsKeepsTheMacAwakeOnlyForAPairedDevice() async throws {
        let folder = try TempFolder()
        let mac = try await MacWithDevices(folder: folder.url)
        let session = "11111111-1111-4111-8111-111111111111"
        let asks = TestHooks.request("PermissionRequest", agent: "pane-1", session: session, #","tool_name":"Bash""#)
        _ = await mac.host.engine.receiveHook(asks)
        #expect(await mac.host.engine.awakeStatus.waiting == nil)
        let paired = try await mac.pair(try mac.phone())
        #expect(await mac.host.engine.awakeStatus.waiting == 1)
        await mac.host.engine.stop()

        let again = try await mac.restarted(in: folder.url)
        _ = await again.host.engine.receiveHook(asks)
        #expect(await eventually { await again.host.engine.awakeStatus.waiting == 1 })
        try await again.call(.remove(device: paired.id))
        #expect(await again.host.engine.awakeStatus.waiting == nil)
    }

    @Test func removalWaitsForTheNetwork() async throws {
        let folder = try TempFolder()
        let mac = try await MacWithDevices(folder: folder.url)
        try await mac.call(.setServers([try .new("dev-1")]))
        let paired = try await mac.pair(try mac.phone())
        mac.network.goDown()
        let state = try await mac.call(.remove(device: paired.id))
        #expect(state.devices.isEmpty)
        #expect(state.leaving.map(\.isRelayTold) == [false] && state.leaving.map(\.untoldServers) == [["dev-1"]])
        #expect(try mac.relay(of: paired).closure == nil)
        await mac.host.engine.stop()

        let again = try await mac.restarted(in: folder.url)
        #expect(await again.isState { $0.devices.isEmpty && $0.leaving.count == 1 })
        #expect(try again.relay(of: paired).closure == nil)
        #expect(
            await eventually {
                again.network.comeBack()
                return try again.relay(of: paired).closure != nil
            }
        )
        #expect(await again.isState { $0.leaving.map(\.isRelayTold) == [true] })
        try await again.call(.serverKeeps(server: "id-dev-1", devices: []))
        #expect(try await again.state == DevicesState())
    }

    @Test func removingDeviceIsGivenNoHandshake() async throws {
        let mac = try await MacWithDevices()
        let paired = try await mac.pair(try mac.phone())
        mac.network.goDown()
        try await mac.call(.remove(device: paired.id))
        let relay = try mac.relay(of: paired)
        let socket = relay.connect()
        relay.ignoresRemoval = true
        mac.network.comeBack()
        #expect(await eventually { relay.requests.last == "remove" })
        let phone = PhoneRelayConnection(
            socket: socket,
            address: FakeRelay.address,
            room: paired.keys.room(cryptography),
            identity: paired.phone.identity,
            version: "1.0.0"
        )
        await phone.start()
        let before = relay.bytesToPhone
        let link = try PairingLink(paired.link, relays: [FakeRelay.address]).mac
        let opening = Task { try await phone.openChannel(to: LinkPeer(link: link, relay: paired.mac.relay)) }
        #expect(await eventually { relay.bytesToMachines > 0 })
        for _ in 0..<200 { await Task.yield() }
        #expect(relay.bytesToPhone == before)
        opening.cancel()
        await phone.close()
    }

    /// The Mac dies right after it kept the pair, and before the relay has its room.
    @Test func crashAfterThePairIsKeptLosesNothing() async throws {
        let folder = try TempFolder()
        let gate = Latch(isOpen: true)
        let mac = try await MacWithDevices(folder: folder.url, network: FakeRelayNetwork(gate: gate))
        let link = try await mac.begin()
        let phone = try mac.phone()
        let pairing = Task { try await phone.pair(with: link) }
        let request = try await mac.request(of: phone)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appending(path: "devices.json").path()))
        gate.close()
        try await mac.call(.connect(request: request))
        let copy = try Self.copy(of: folder)
        #expect(mac.network.rooms.count == 1 && phone.answer == nil)
        pairing.cancel()
        await mac.host.engine.stop()
        gate.open()

        let again = try await mac.restarted(in: copy.url)
        #expect(await again.isState { $0.devices.count == 1 })
        #expect(await eventually { again.network.rooms.count == 2 })
        let room = try #require(again.network.rooms.first { if case .pair = $0 { true } else { false } })
        #expect(await eventually { again.network.relay(in: room)?.isMade == true })
        #expect(again.keys.writes == 1)
    }

    /// The Mac dies once the room is there and the answer is on its way: the phone may have it.
    @Test func crashAfterTheAnswerLeavesAWorkingPair() async throws {
        let folder = try TempFolder()
        let mac = try await MacWithDevices(folder: folder.url)
        let link = try await mac.begin()
        let phone = try mac.phone()
        async let lost = phone.pair(with: link, keepsAnswer: false)
        try await mac.call(.connect(request: try await mac.request(of: phone)))
        let answer = try await lost.get()
        let copy = try Self.copy(of: folder)
        await mac.host.engine.stop()

        let again = try await mac.restarted(in: copy.url)
        let paired = MacWithDevices.Paired(phone: phone, mac: answer, link: link, keys: phone.keys(with: answer))
        #expect(await eventually { try again.relay(of: paired).memberCount == 1 })
        let (_, client) = try await again.client(of: paired)
        _ = try await HostPower(client: client).status()
    }

    @Test(arguments: [true, false])
    func crashDuringARemovalDoesNotBringTheDeviceBack(beforeTheRelay: Bool) async throws {
        let folder = try TempFolder()
        let mac = try await MacWithDevices(folder: folder.url)
        let paired = try await mac.pair(try mac.phone())
        let relay = try mac.relay(of: paired)
        if beforeTheRelay { mac.network.goDown() } else { relay.hidesClosure = true }
        try await mac.call(.remove(device: paired.id))
        if !beforeTheRelay { #expect(await eventually { relay.closure != nil }) }
        // The answer of the relay is not on the disk.
        #expect(try await mac.state.leaving.map(\.isRelayTold) == [false])
        let copy = try Self.copy(of: folder)
        await mac.host.engine.stop()
        relay.hidesClosure = false

        let again = try await mac.restarted(in: copy.url)
        #expect(
            await eventually {
                again.network.comeBack()
                return try await again.state == DevicesState()
            }
        )
        #expect(relay.closure?.way == .removed)
        #expect(try await again.refusal(of: paired) == .refused(.closed))
    }

    @Test func whatTheDiskRefusesIsNotPairedAndIsRemovedAllTheSame() async throws {
        let folder = try TempFolder()
        let data = try folder.folder("data")
        let mac = try await MacWithDevices(folder: data)
        let paired = try await mac.pair(try mac.phone())
        let link = try await mac.begin()
        let phone = try mac.phone("Other")
        let pairing = Task { try await phone.pair(with: link) }
        let request = try await mac.request(of: phone)
        let path = data.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
        await #expect(throws: HostError.refused(.devicesNotSaved)) { try await mac.call(.connect(request: request)) }
        #expect(try await mac.state.devices.map(\.id) == [paired.id])
        #expect(phone.answer == nil)
        await #expect(throws: HostError.refused(.devicesNotSaved)) {
            try await mac.call(.remove(device: paired.id))
        }
        #expect(await mac.isState { $0.devices.isEmpty })
        #expect(await eventually { try mac.relay(of: paired).closure != nil })
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        try await mac.call(.connect(request: request))
        _ = try await pairing.value.get()
        #expect(try await mac.state.devices.map(\.name) == ["Other"])
    }

    @Test func relayThatLostItsDataHearsOfServersAndRemovalsAgain() async throws {
        let mac = try await MacWithDevices()
        try await mac.call(.setServers([try .new("dev-1")]))
        let (gone, stays) = (try await mac.pair(try mac.phone("Gone")), try await mac.pair(try mac.phone("Stays")))
        try await mac.call(.remove(device: gone.id))
        #expect(await mac.isState { $0.leaving.map(\.isRelayTold) == [true] })
        let relays = [try mac.relay(of: gone), try mac.relay(of: stays)]
        for relay in relays { relay.loseData() }
        #expect(
            await eventually {
                mac.network.change()
                return relays[1].servers?.count == 1
            }
        )
        #expect(await eventually { relays[0].closure?.way == .removed })
        #expect(relays[0].servers == relays[1].servers)
        #expect(await mac.isState { $0.leaving.map(\.isRelayTold) == [true] && $0.devices.count == 1 })
    }

    @Test func removalInAnEmptyRelayNamesTheServersFirst() async throws {
        let mac = try await MacWithDevices()
        try await mac.call(.setServers([try .new("dev-1")]))
        let paired = try await mac.pair(try mac.phone())
        let relay = try mac.relay(of: paired)
        mac.network.goDown()
        try await mac.call(.remove(device: paired.id))
        relay.loseData()
        mac.network.comeBack()
        #expect(await eventually { relay.closure != nil })
        #expect(relay.servers?.count == 1 && relay.requests.suffix(2) == ["servers", "remove"])
    }

    @Test func onlyATrueSignatureEndsAPair() async throws {
        let mac = try await MacWithDevices()
        let paired = try await mac.pair(try mac.phone())
        let other = try await mac.pair(try mac.phone())
        let relay = try mac.relay(of: paired)
        let stranger = cryptography.newSigningKey()
        let strangers = PairKeys(
            phone: paired.keys.phone,
            mac: paired.keys.mac,
            owner: try cryptography.publicKey(of: stranger)
        )
        let left = try Self.leave(paired, cryptography)
        let forged = [
            PairClosure(way: .removed, signature: left, keys: paired.keys),
            PairClosure(
                way: .removed,
                signature: try strangers.removal(by: stranger, cryptography: cryptography),
                keys: strangers
            ),
            PairClosure(way: .left, signature: try Self.leave(other, cryptography), keys: paired.keys),
            PairClosure(way: .left, signature: try Self.leave(other, cryptography), keys: other.keys),
        ]
        for (count, closure) in forged.enumerated() {
            #expect(
                await eventually {
                    mac.network.change()
                    return relay.memberCount == 1
                }
            )
            relay.lie(FakeRelay.text(of: closure), thenClosing: 4410)
            #expect(await eventually { mac.platform.errors.count { $0.contains("true signature") } == count + 1 })
            #expect(try await mac.state.devices.count == 2)
        }
        #expect(
            await eventually {
                mac.network.change()
                return relay.memberCount == 1
            }
        )
        relay.lie(FakeRelay.text(of: PairClosure(way: .left, signature: left, keys: paired.keys)))
        #expect(await mac.isState { $0.devices.map(\.id) == [other.id] && $0.leaving.isEmpty })
    }

    @Test func deviceThatLeavesByItselfIsGone() async throws {
        let mac = try await MacWithDevices()
        let paired = try await mac.pair(try mac.phone())
        let other = try await mac.pair(try mac.phone())
        let (connection, _) = try await mac.client(of: paired)
        let (_, stays) = try await mac.client(of: other)
        await connection.ask(
            try .close(paired.keys.room(cryptography), phone: paired.phone.identity.relay, cryptography: cryptography)
        )
        #expect(await mac.isState { $0.devices.map(\.id) == [other.id] && $0.leaving.isEmpty })
        #expect(await eventually { await mac.host.engine.connectedDevices.count == 1 })
        _ = try await HostPower(client: stays).status()
    }

    private static func leave(_ paired: MacWithDevices.Paired, _ cryptography: SwiftCryptography) throws -> Signature {
        let request = try RelayRequest.close(
            paired.keys.room(cryptography),
            phone: paired.phone.identity.relay,
            cryptography: cryptography
        )
        guard case .close(let signature) = request else { throw CancellationError() }
        return signature
    }

    @Test func oneDeviceGoesAndTheOtherStays() async throws {
        let mac = try await MacWithDevices()
        let (one, two) = (try await mac.pair(try mac.phone("One")), try await mac.pair(try mac.phone("Two")))
        #expect(one.keys.mac == two.keys.mac && one.id != two.id)
        let (_, client) = try await mac.client(of: two)
        try await mac.call(.remove(device: one.id))
        #expect(await mac.isState { $0.leaving.isEmpty })
        _ = try await HostPower(client: client).status()
        #expect(try mac.relay(of: two).closure == nil)
        #expect(try await mac.state.devices.map(\.name) == ["Two"])
    }

    @Test func twoMacsOfOnePhoneKnowNothingOfEachOther() async throws {
        let network = FakeRelayNetwork()
        let one = try await MacWithDevices(network: network, name: "One")
        let two = try await MacWithDevices(network: network, name: "Two")
        let (first, second) = (try await one.pair(try one.phone()), try await two.pair(try two.phone()))
        #expect(first.mac.name.text == "One" && second.mac.name.text == "Two")
        #expect(Set([first.keys.mac, first.keys.owner, second.keys.mac, second.keys.owner]).count == 4)
        let (_, client) = try await two.client(of: second)
        try await one.call(.remove(device: first.id))
        #expect(await one.isState { $0 == DevicesState() })
        _ = try await HostPower(client: client).status()
        #expect(try await two.state.devices.count == 1)
    }

    private static func copy(of folder: TempFolder) throws -> TempFolder {
        let copy = try TempFolder()
        for file in try FileManager.default.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: nil) {
            try FileManager.default.copyItem(at: file, to: copy.url.appending(path: file.lastPathComponent))
        }
        return copy
    }
}
