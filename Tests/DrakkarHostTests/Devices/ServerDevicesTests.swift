import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct ServerDevicesTests {
    private let cryptography = SwiftCryptography()
    private let network = FakeRelayNetwork()

    private func pair() async throws -> (  // swiftlint:disable:this large_tuple - each test takes all three apart
        mac: MacWithDevices, paired: MacWithDevices.Paired, server: ServerWithDevices
    ) {
        let mac = try await MacWithDevices(network: network)
        return (mac, try await mac.pair(try mac.phone()), try ServerWithDevices(network: network))
    }

    private func isIn(_ server: ServerWithDevices, _ paired: MacWithDevices.Paired) async -> Bool {
        await eventually { try await server.isIn(paired) }
    }

    @Test func onlyAProvenWindowBringsDevicesAndOnlyItsOwn() async throws {
        let (mac, paired, server) = try await pair()
        let known = try await server.add(to: mac)
        let trust: DeviceTrust = try await mac.window.devices(.trust(server: known.id))
        var peers: [HostEngine.Peer] = [.window, .socket]
        #if DEBUG
            peers.append(.responder)
        #endif
        for peer in peers {
            let client = try await MacWithDevices.client(of: server.host, as: peer)
            await #expect(throws: HostError.unauthorized) { try await HostServerDevices(client: client).sync(trust) }
        }
        let window = try await server.window()
        try await server.prove(window, by: mac)
        let other = try await MacWithDevices(network: network)
        _ = try await other.pair(try other.phone())
        let others = try await server.add(to: other)
        let foreign: DeviceTrust = try await other.window.devices(.trust(server: others.id))
        await #expect(throws: HostError.unauthorized) { try await HostServerDevices(client: window).sync(foreign) }
        #expect(try server.devices().isEmpty)

        #expect(try await server.sync(known, of: mac, over: window) == [paired.id])
        #expect(try server.devices() == [paired.id])
        #expect(await isIn(server, paired))
        let device = try await paired.call(known, on: try await paired.phone.enter(paired.mac))
        await #expect(throws: HostError.unauthorized) { try await HostServerDevices(client: device).sync(trust) }
        await #expect(throws: HostError.unauthorized) { try await HostServerDevices(client: device).challenge() }
    }

    @Test func deviceTheServerCannotHoldKeepsNoOtherOutOfTheList() async throws {
        let (mac, _, server) = try await pair()
        let (known, window) = try await server.given(by: mac)
        let trust: DeviceTrust = try await mac.window.devices(.trust(server: known.id))
        let good = try #require(trust.devices.first)
        func number(_ value: Int) -> String { String(repeating: "0", count: 60) + String(format: "%04x", value) }
        func device(_ id: String? = nil, link: String? = nil, relay: String? = nil, push: String? = nil)
            throws -> DeviceTrust.Device
        {
            let phone = try #require(SigningPublicKey(hex: relay ?? number(1)))
            let keys = PairKeys(phone: phone, mac: try .init(hexOf: trust.relay), owner: try .init(hexOf: trust.owner))
            return DeviceTrust.Device(
                id: id ?? keys.room(cryptography).hex,
                name: "Other",
                link: link ?? number(2),
                relay: phone.hex,
                push: push ?? number(3)
            )
        }
        func sync(_ devices: [DeviceTrust.Device]) async throws -> [String] {
            try await HostServerDevices(client: window).sync(
                DeviceTrust(relay: trust.relay, owner: trust.owner, devices: devices)
            ).devices
        }
        let bad: [DeviceTrust.Device] = [
            try device(String(repeating: "00", count: 16)), try device(""), try device(link: ""),
            try device(push: "00"), try device(push: number(2)), try device(relay: trust.owner),
            try device(relay: trust.relay), try device(relay: known.relay), try device(link: known.link),
            try device(link: good.link), good,
        ]
        for device in bad { #expect(try await sync([good, device]) == [good.id]) }
        let many = try (0..<DeviceLimits.devices).map { try device(link: number(100 + $0), relay: number(1000 + $0)) }
        #expect(try await sync([good] + many) == [good.id] + many.dropLast().map(\.id))
        #expect(try await sync([good] + bad) == [good.id])
        let kept = try server.devices()
        #expect(kept == [good.id])
        for relay in ["", known.relay] {
            await #expect(throws: HostError.refused(.devicesNotTaken)) {
                try await HostServerDevices(client: window).sync(
                    DeviceTrust(relay: relay, owner: trust.owner, devices: [])
                )
            }
        }
        #expect(try server.devices() == kept)
        #expect(try await sync([try device(link: "")]).isEmpty)
        #expect(try server.devices().isEmpty)
    }

    @Test func serverWhoseDiskRefusesTheFolderSaysSo() async throws {
        let engine = HostEngine.serverForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "server"), build: "test-build"),
            platform: InProcessHost.systemPlatform,
            storage: .inMemory,
            adapters: HostAgentAdapters(
                [ClaudeHostAdapter(folders: InProcessHost.noClaude)],
                registry: AgentRegistry([])
            ),
            refusesFolders: true
        )
        let client = DeviceStand.client()
        try await client.connect(over: await engine.connectInMemory(as: .socket))
        await #expect(throws: HostError.refused(.noDevicesFolder)) {
            try await HostServerDevices(client: client).challenge()
        }
        await engine.stop()
    }

    @Test func deviceFindsTheServerInTheListOfItsMacAndTheMacIsNotNeeded() async throws {
        let (mac, paired, server) = try await pair()
        let (_, toMac) = try await mac.client(of: paired)
        var news = await toMac.events([.servers]).makeAsyncIterator()
        _ = try await news.next()
        let (known, _) = try await server.given(by: mac)
        guard case .event(let event) = try await news.next(), case .servers(let servers) = event.body else {
            Issue.record("no servers")
            return
        }
        let seen = try #require(servers.first)
        #expect(seen == ServerOfMac(name: "dev-1", link: known.link, relay: known.relay))
        #expect(await isIn(server, paired))
        await mac.host.engine.stop()
        #expect(await eventually { try mac.relay(of: paired).memberCount == 1 })
        let connection = try await paired.phone.enter(paired.mac)
        let client = try await paired.call(known, on: connection)
        _ = try await HostPower(client: client).status()
        await #expect(throws: HostError.unauthorized) { try await client.call(.hostCheck, Empty()) }
    }

    @Test func serverWithoutDevicesOpensNoSocketAndKeepsItsListOverARestart() async throws {
        let (mac, paired, server) = try await pair()
        let dials = network.dials.count
        _ = try await server.add(to: mac)
        try await server.prove(try await server.window(), by: mac)
        #expect(try mac.relay(of: paired).memberCount == 1 && network.dials.count == dials)
        _ = try await server.given(by: mac)
        #expect(await isIn(server, paired))
        let again = try await server.restarted()
        #expect(await isIn(again, paired))
        #expect(await eventually { await again.host.engine.hasResponder })
    }

    @Test func serverRefusedBeforeItsMacNamedItComesInAtTheNextList() async throws {
        let (mac, paired, server) = try await pair()
        let keys = try #require(try await server.command("--owner", try await mac.owner))
        let window = try await server.window()
        try await server.prove(window, by: mac)
        let known = DeviceServer(id: "id-dev-1", name: "dev-1", link: keys.link, relay: keys.relay)
        let trust = DeviceTrust(
            relay: paired.mac.relay.hex,
            owner: paired.mac.owner.hex,
            devices: [
                DeviceTrust.Device(
                    id: paired.id,
                    name: "iPhone",
                    link: paired.phone.identity.publicKeys.link.hex,
                    relay: paired.keys.phone.hex,
                    push: String(repeating: "05", count: 32)
                )
            ]
        )
        _ = try await HostServerDevices(client: window).sync(trust)
        #expect(await eventually { server.pauses.durations == [.seconds(15 * 60)] })
        #expect(try await server.isIn(paired) == false)
        try await mac.call(.setServers([known]))
        #expect(await mac.isState { $0.delivery?.servers.map(\.rooms) == [[paired.id]] })
        #expect(try await server.isIn(paired) == false)
        _ = try await HostServerDevices(client: window).sync(trust)
        #expect(await isIn(server, paired))
        #expect(server.pauses.durations.count == 1)
    }

    @Test func listThatComesDuringATryIsWorthAnother() async throws {
        let gate = Latch(isOpen: true)
        let network = FakeRelayNetwork(gate: gate)
        let mac = try await MacWithDevices(network: network)
        let paired = try await mac.pair(try mac.phone())
        let server = try ServerWithDevices(network: network)
        let known = try await server.add(to: mac)
        let trust: DeviceTrust = try await mac.window.devices(.trust(server: known.id))
        try await mac.call(.setServers([]))
        #expect(await eventually { try mac.relay(of: paired).servers == [] })
        let window = try await server.window()
        try await server.prove(window, by: mac)
        func tries() -> Int { network.dials.count { $0.room == paired.room } - 1 }
        gate.close()
        _ = try await HostServerDevices(client: window).sync(trust)
        #expect(await eventually { tries() == 1 })
        _ = try await HostServerDevices(client: window).sync(trust)
        gate.open()
        #expect(await eventually { server.pauses.durations == [.seconds(15 * 60)] })
        #expect(tries() == 2)
        try await mac.call(.setServers([known]))
        #expect(await mac.isState { $0.delivery?.servers.map(\.rooms) == [[paired.id]] })
        _ = try await HostServerDevices(client: window).sync(trust)
        #expect(await isIn(server, paired))
        #expect(tries() == 3)
    }

    @Test func listDoesNotHurryAServerThatTheRelayDoesNotReach() async throws {
        let (mac, paired, server) = try await pair()
        let known = try await server.add(to: mac)
        let window = try await server.window()
        try await server.prove(window, by: mac)
        network.fail(.unreachable)
        try await server.sync(known, of: mac, over: window)
        #expect(await eventually { server.pauses.durations == [.seconds(1)] })
        let tries = network.dials.count
        try await server.sync(known, of: mac, over: window)
        for _ in 0..<50 { _ = try await mac.state }
        #expect(network.dials.count == tries)
        server.pauses.endLast()
        #expect(await isIn(server, paired))
    }

    @Test func removedDeviceIsCutOffAtOnceAndTheOtherStays() async throws {
        let (mac, paired, server) = try await pair()
        let second = try await mac.pair(try mac.phone("Second"))
        let (known, window) = try await server.given(by: mac)
        #expect(await isIn(server, paired))
        #expect(await isIn(server, second))
        let gone = try await paired.call(known, on: try await paired.phone.enter(paired.mac))
        let stays = try await second.call(known, on: try await second.phone.enter(second.mac))
        let trust: DeviceTrust = try await mac.window.devices(.trust(server: known.id))
        let left = trust.devices.filter { $0.id != paired.id }
        let kept = try await HostServerDevices(client: window).sync(
            DeviceTrust(relay: trust.relay, owner: trust.owner, devices: left)
        )
        #expect(kept.devices == [second.id])
        #expect(await server.host.engine.connectedDevices.map(\.rawValue) == [second.id])
        #expect(await eventually { await gone.state == .disconnected })
        #expect(await eventually { try await server.isIn(paired) == false })
        _ = try await HostPower(client: stays).status()
        #expect(try server.devices() == [second.id])
        #expect(try await HostServerDevices(client: window).sync(trust).devices == [second.id])
        #expect(try server.devices() == [second.id])
        let late = DeviceStand.client()
        let peer = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: paired.id))
        await #expect(throws: (any Error).self) {
            try await late.connect(over: await server.host.engine.connectInMemory(as: peer))
        }
    }

    @Test func removedDeviceStaysRemovedOverARestart() async throws {
        let (mac, paired, server) = try await pair()
        let (known, window) = try await server.given(by: mac)
        #expect(await isIn(server, paired))
        let trust: DeviceTrust = try await mac.window.devices(.trust(server: known.id))
        _ = try await HostServerDevices(client: window).sync(
            DeviceTrust(relay: trust.relay, owner: trust.owner, devices: [])
        )
        #expect(try server.devices().isEmpty)
        let again = try await server.restarted()
        #expect(await eventually { !(await again.host.engine.hasResponder) })
        #expect(try await again.isIn(paired) == false)
    }

    @Test(arguments: [true, false])
    func whatTheDiskRefusesIsNotAddedAndIsRemovedAllTheSame(refusesTheLock: Bool) async throws {
        let (mac, paired, server) = try await pair()
        let (known, window) = try await server.given(by: mac)
        #expect(await isIn(server, paired))
        let client = try await paired.call(known, on: try await paired.phone.enter(paired.mac))
        let second = try await mac.pair(try mac.phone("Second"))
        let path = server.folder.url.path(percentEncoded: false)
        if refusesTheLock { try FileManager.default.removeItem(atPath: path + "/lock") }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
        await #expect(throws: HostError.refused(.devicesNotSaved)) {
            try await server.sync(known, of: mac, over: window)
        }
        #expect(await server.host.engine.connectedDevices.count == 1)
        #expect(try await server.isIn(second) == false)
        try await mac.call(.remove(device: paired.id))
        await #expect(throws: HostError.refused(.devicesNotSaved)) {
            try await server.sync(known, of: mac, over: window)
        }
        #expect(await server.host.engine.connectedDevices.isEmpty)
        #expect(await eventually { await client.state == .disconnected })
        #expect(try await mac.state.leaving.first?.untoldServers == ["dev-1"])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        #expect(try await server.sync(known, of: mac, over: window) == [second.id])
        #expect(await mac.isState { $0.leaving.isEmpty })
    }

    @Test func twoMacsOfOneServerDoNotTouchEachOthersDevices() async throws {
        let (one, first, server) = try await pair()
        let two = try await MacWithDevices(network: network, name: "Two")
        let second = try await two.pair(try two.phone())
        let (known, window) = try await server.given(by: one)
        let (same, _) = try await server.given(by: two)
        #expect(same.link == known.link && same.relay == known.relay)
        #expect(await isIn(server, first))
        #expect(await isIn(server, second))
        let stays = try await second.call(known, on: try await second.phone.enter(second.mac))
        try await one.call(.remove(device: first.id))
        try await server.sync(known, of: one, over: window)
        #expect(try server.devices() == [second.id])
        #expect(await eventually { try await server.isIn(first) == false })
        _ = try await HostPower(client: stays).status()

        _ = try await server.command("--forget", try await two.owner)
        #expect(await eventually { await stays.state == .disconnected })
        #expect(await eventually { try await server.isIn(second) == false })
        #expect(try server.files.macs().map(\.owner) == [first.mac.owner])
    }

    @Test(arguments: [true, false])
    func forgottenMacTakesItsDevicesAndComesBackWithThem(isRunning: Bool) async throws {
        let (mac, paired, first) = try await pair()
        var server = first
        let (_, window) = try await server.given(by: mac)
        #expect(await isIn(server, paired))
        if isRunning {
            _ = try await server.command("--forget", try await mac.owner)
            #expect(await eventually { await window.state == .disconnected })
        } else {
            await server.host.engine.stop()
            _ = try await server.command("--forget", try await mac.owner)
            server = try ServerWithDevices(folder: server.folder, network: network)
        }
        #expect(await eventually { try await server.isIn(paired) == false })
        #expect(try server.devices().isEmpty)
        _ = try await server.given(by: mac)
        #expect(await isIn(server, paired))
    }

    @Test func deviceRemovedWhileTheServerWasAwayFromItsMacIsGoneThereToo() async throws {
        let (mac, paired, server) = try await pair()
        let (known, _) = try await server.given(by: mac)
        #expect(await isIn(server, paired))
        await server.host.engine.stop()
        try await mac.call(.remove(device: paired.id))
        #expect(await mac.isState { $0.leaving.map(\.isRelayTold) == [true] })
        #expect(try await paired.phone.enter(paired.mac).ended() == .refused(.closed))
        #expect(try server.devices() == [paired.id])
        let again = try ServerWithDevices(folder: server.folder, network: network)
        #expect(await eventually { try again.devices().isEmpty })
        #expect(await eventually { !(await again.host.engine.hasResponder) })
        #expect(try again.files.macs().map(\.owner.hex) == [try await mac.owner])
        #expect(try await mac.state.leaving.first?.untoldServers == [known.name])
        _ = try await again.given(by: mac)
        #expect(await mac.isState { $0 == DevicesState() })
    }

    @Test func onlyATrueSignatureEndsAPairOnTheServer() async throws {
        let (mac, paired, server) = try await pair()
        let other = try await mac.pair(try mac.phone())
        _ = try await server.given(by: mac)
        #expect(await isIn(server, paired))
        let relay = try mac.relay(of: paired)
        await mac.host.engine.stop()
        #expect(await eventually { relay.memberCount == 1 })
        let stranger = cryptography.newSigningKey()
        let strangers = PairKeys(
            phone: paired.keys.phone,
            mac: paired.keys.mac,
            owner: try cryptography.publicKey(of: stranger)
        )
        let forged = [
            PairClosure(way: .removed, signature: try .init(repeating: 7), keys: paired.keys),
            PairClosure(
                way: .removed,
                signature: try strangers.removal(by: stranger, cryptography: cryptography),
                keys: strangers
            ),
            PairClosure(way: .left, signature: try leave(other), keys: other.keys),
        ]
        for (count, closure) in forged.enumerated() {
            #expect(
                await eventually {
                    network.change()
                    return relay.memberCount == 1
                }
            )
            relay.lie(FakeRelay.text(of: closure), thenClosing: 4410)
            #expect(await eventually { server.platform.errors.count { $0.contains("true signature") } == count + 1 })
            #expect(try server.devices().count == 2)
        }
        #expect(
            await eventually {
                network.change()
                return relay.memberCount == 1
            }
        )
        relay.lie(FakeRelay.text(of: PairClosure(way: .left, signature: try leave(paired), keys: paired.keys)))
        #expect(await eventually { try server.devices() == [other.id] })
        #expect(await eventually { relay.memberCount == 0 })
    }

    private func leave(_ paired: MacWithDevices.Paired) throws -> Signature {
        let request = try RelayRequest.close(
            paired.keys.room(cryptography),
            phone: paired.phone.identity.relay,
            cryptography: cryptography
        )
        guard case .close(let signature) = request else { throw CancellationError() }
        return signature
    }

    @Test(arguments: [ServerDeviceFiles.keysName, ServerDeviceFiles.macsName])
    func filesThatStopReadingCutEveryDeviceOff(_ name: String) async throws {
        let (mac, paired, server) = try await pair()
        _ = try await server.given(by: mac)
        #expect(await isIn(server, paired))
        let file = server.folder.url.appending(path: name)
        let bytes = try Data(contentsOf: file)
        try Data("{".utf8).write(to: file)
        #expect(await eventually { try !(#require(network.relay(in: paired.room)).memberCount == 2) })
        #expect(server.platform.errors.contains { $0.contains("devices' files") })
        #expect(try Data(contentsOf: file) == Data("{".utf8))
        try bytes.write(to: file)
        let path = file.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(await isIn(server, paired))
    }
}

extension Signature {
    fileprivate init(repeating byte: UInt8) throws {
        self = try #require(Signature(Array(repeating: byte, count: 64)))
    }
}
