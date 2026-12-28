import DrakkarHost
import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite(.hangGuard)
struct ServerDevicesRunnerTests {
    @Test func withoutDevicesNoServerIsAskedAnything() async throws {
        let mac = try DevicesStand()
        let server = try await mac.add("dev-1")
        // A code nobody took makes the keys, and there is still no device.
        _ = try await mac.call(.begin, as: DeviceCode.self)
        _ = try await mac.call(.cancel)
        #expect(mac.machines.rename("dev-1", to: "dev-2") == nil)
        await mac.disconnect(server)
        try await mac.connect(server, as: "dev-2")
        await mac.runner.withdraw(from: "dev-2", isReached: true)
        await mac.machines.remove("dev-2")
        #expect(try await mac.settledCalls(of: server) == 0)
        #expect(mac.owners.commands.isEmpty)
        #expect(try await mac.state.delivery == nil)
        await mac.stop()
    }

    @Test func firstDeviceReachesEveryServerAndTheirOwnersAreGivenOnceAConnection() async throws {
        let mac = try DevicesStand()
        let servers = [try await mac.add("dev-1"), try await mac.add("dev-2")]
        let paired = try await mac.pair()
        for server in servers {
            #expect(await mac.isEventuallyIn(server, paired))
            #expect(try server.kept() == [paired.keys.phone.hex])
        }
        let second = try await mac.pair()
        for server in servers {
            #expect(await mac.isEventuallyIn(server, second))
            #expect(server.calls.count { $0 == "devices.prove" } == 1)
        }
        #expect(mac.owners.commands.sorted() == ["dev-1 --owner", "dev-2 --owner"])
        let count = try await mac.settledCalls(of: servers[0])
        let connection = try await second.phone.enter(second.mac)
        let client = try await second.phone.call(second.mac, second.link, on: connection)
        #expect(await mac.isState { $0.devices.last?.isConnected == true })
        _ = try await HostPower(client: client).status()
        await connection.close()
        #expect(await mac.isState { $0.devices.last?.isConnected == false })
        #expect(try await mac.settledCalls(of: servers[0]) == count)
        await mac.disconnect(servers[0])
        try await mac.connect(servers[0])
        #expect(await eventually { mac.owners.commands.count == 3 })
        await mac.stop()
    }

    @Test func serverOutOfReachHearsOfEverythingOnceItConnects() async throws {
        let mac = try DevicesStand()
        let server = try await mac.add("dev-1", connected: false)
        let (one, two) = (try await mac.pair(), try await mac.pair())
        #expect(mac.owners.commands.isEmpty)
        try await mac.connect(server)
        #expect(await mac.isEventuallyIn(server, one))
        #expect(await mac.isEventuallyIn(server, two))
        await mac.disconnect(server)
        _ = try await mac.call(.remove(device: one.id))
        #expect(try await mac.state.leaving.first?.untoldServers == ["dev-1"])
        try await mac.connect(server)
        #expect(await mac.isState { $0.leaving.isEmpty })
        #expect(try server.kept() == [two.keys.phone.hex])
        _ = try await mac.call(.remove(device: two.id))
        #expect(await mac.isState { $0 == DevicesState() })
        #expect(try server.kept().isEmpty)
        await mac.stop()
    }

    @Test func lastRemovalReachesTheServerAfterARestartOfTheMac() async throws {
        let first = try DevicesStand()
        let server = try await first.add("dev-1")
        let paired = try await first.pair()
        #expect(await first.isEventuallyIn(server, paired))
        await first.disconnect(server)
        await server.engine.stop()
        _ = try await first.call(.remove(device: paired.id))
        #expect(await first.isState { $0.leaving.map(\.isRelayTold) == [true] })
        #expect(try server.kept() == [paired.keys.phone.hex])
        let mac = try await first.restarted()
        #expect(await mac.isState { $0.delivery?.owner == paired.keys.owner.hex })
        await mac.restart(server)
        try await mac.connect(server)
        #expect(await mac.isState { $0 == DevicesState() })
        #expect(try server.kept().isEmpty)
        #expect(mac.owners.commands == ["dev-1 --owner"])
        let reads = mac.keys.reads.count
        let quiet = try await mac.restarted()
        #expect(await quiet.isState { $0 == DevicesState() })
        #expect(quiet.keys.reads.count == reads)
        await quiet.stop()
    }

    @Test func serverComesBackAsSoonAsARelayThatLostItsDataKnowsIt() async throws {
        let mac = try DevicesStand()
        let server = try await mac.add("dev-1")
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(server, paired))
        let relay = try #require(mac.network.relay(in: .pair(paired.room)))
        #expect(await eventually { relay.memberCount == 2 })
        _ = try await mac.settledCalls(of: server)
        relay.loseData()
        let dials = server.network.dials.count
        #expect(
            await eventually {
                server.network.change()
                return server.network.dials.count > dials
            }
        )
        _ = try await mac.settledCalls(of: server)
        #expect(relay.memberCount == 0)
        mac.network.change()
        #expect(await mac.isEventuallyIn(server, paired))
        await mac.stop()
    }

    @Test func oneServerThatFailsHoldsUpNoOther() async throws {
        let mac = try DevicesStand()
        let (bad, good) = (try await mac.add("bad"), try await mac.add("good"))
        mac.owners.failing = ["bad"]
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(good, paired))
        #expect(bad.calls.isEmpty)
        #expect(try await mac.state.delivery?.servers.map(\.server.name) == ["good"])
        mac.owners.failing = []
        await mac.disconnect(bad)
        try await mac.connect(bad)
        #expect(await mac.isEventuallyIn(bad, paired))
        #expect(await mac.isEventuallyIn(good, paired))
        await mac.stop()
    }

    enum Unfit: CaseIterable, Sendable {
        case upperCase, short, oneKeyTwice, relayOfAnother, linkOfAnother, tooMany
    }

    @Test(arguments: Unfit.allCases)
    func serverThatDoesNotFitHoldsUpNoOther(_ unfit: Unfit) async throws {
        let mac = try DevicesStand()
        let (one, two) = (try await mac.add("dev-1"), try await mac.add("dev-2"))
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(one, paired))
        #expect(await mac.isEventuallyIn(two, paired))
        let known = try #require(try await mac.known(one))
        let own = try LinkIdentity.new(SwiftCryptography()).publicKeys
        let (link, relay) = (own.link.hex, own.relay.hex)
        switch unfit {
        case .upperCase:
            mac.owners.answers["other"] = ServerDeviceKeys(link: link.uppercased(), relay: relay.uppercased())
        case .short: mac.owners.answers["other"] = ServerDeviceKeys(link: "0a", relay: "0b")
        case .oneKeyTwice: mac.owners.answers["other"] = ServerDeviceKeys(link: link, relay: link)
        case .relayOfAnother: mac.owners.answers["other"] = ServerDeviceKeys(link: link, relay: known.relay)
        case .linkOfAnother: mac.owners.answers["other"] = ServerDeviceKeys(link: known.link, relay: relay)
        case .tooMany:
            func key(_ number: Int) -> String { String(format: "%064x", number) }
            let more = (2..<DeviceLimits.servers).map { number in
                DeviceServer(id: "more-\(number)", name: "more", link: key(number), relay: key(100 + number))
            }
            _ = try await mac.settledCalls(of: two)
            let servers = try #require(try await mac.state.delivery).servers.map(\.server) + more
            _ = try await mac.call(.setServers(servers))
        }
        let other = try await mac.add("other")
        #expect(await eventually { !mac.pauses.durations.isEmpty })
        #expect(try await mac.known(other) == nil)

        #expect(mac.machines.rename("dev-1", to: "build box") == nil)
        #expect(await mac.isState { $0.delivery?.servers.first?.server.name == "build box" })
        await mac.machines.remove("dev-2")
        #expect(await mac.isState { $0.delivery?.servers.contains { $0.server.name == "dev-2" } == false })
        #expect(try await mac.known(one)?.relay == known.relay)
        if unfit == .tooMany {
            #expect(await mac.isEventuallyIn(other, paired))
        } else {
            #expect(try await mac.known(other) == nil)
        }
        await mac.stop()
    }

    @Test func deliveryThatFailedIsTriedAgainByItself() async throws {
        let mac = try DevicesStand()
        let paired = try await mac.pair()
        // The news of the pairing would each start a try too.
        for _ in 0..<50 { _ = try await mac.state }
        mac.owners.failing = ["dev-1"]
        let server = try await mac.add("dev-1")
        for count in 1...6 {
            #expect(await eventually { mac.pauses.durations.count == count })
            if count < 6 { mac.pauses.endLast() }
        }
        let grown: [Duration] = [
            .seconds(30), .seconds(60), .seconds(120), .seconds(240), .seconds(300), .seconds(300),
        ]
        #expect(mac.pauses.durations == grown)
        mac.owners.failing = []
        mac.pauses.endLast()
        #expect(await mac.isEventuallyIn(server, paired))
        _ = try await mac.settledCalls(of: server)

        mac.network.goDown()
        let path = server.folder.url.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
        _ = try await mac.call(.remove(device: paired.id))
        #expect(await eventually { mac.pauses.durations == grown + [.seconds(30)] })
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        mac.pauses.endLast()
        #expect(await eventually { try server.kept().isEmpty })
        await mac.stop()
    }

    @Test func serverConnectedBeforeTheListCameIsAskedOnce() async throws {
        let mac = try DevicesStand()
        let server = try await mac.add("dev-1")
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(server, paired))
        _ = try await mac.settledCalls(of: server)
        mac.runner.stop()
        mac.owners.failing = ["dev-1"]
        let before = mac.owners.commands
        mac.runner.start()
        #expect(await eventually { !mac.pauses.durations.isEmpty })
        #expect(mac.pauses.durations == [.seconds(30)])
        #expect(mac.owners.commands == before + ["dev-1 --owner"])
        await mac.stop()
    }

    @Test func serverBeingRemovedIsNotToldOfTheDevicesAgain() async throws {
        let mac = try DevicesStand()
        let server = try await mac.add("dev-1")
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(server, paired))
        await mac.runner.withdraw(from: "dev-1", isReached: true)
        #expect(try server.trusted().isEmpty)
        await mac.disconnect(server)
        try await mac.connect(server)
        _ = try await mac.pair()
        _ = try await mac.settledCalls(of: server)
        #expect(mac.owners.commands == ["dev-1 --owner", "dev-1 --forget"])

        await mac.machines.remove("dev-1")
        await mac.disconnect(server)
        mac.save(server)
        try await mac.connect(server)
        #expect(await mac.isEventuallyIn(server, paired))
        await mac.stop()
    }

    @Test func commandUnderWayBringsNoTrustBackToAServerBeingRemoved() async throws {
        let mac = try DevicesStand()
        _ = try await mac.pair()
        mac.owners.trustGate = Latch()
        let server = try await mac.add("dev-1")
        #expect(await eventually { mac.owners.commands == ["dev-1 --owner"] })
        await mac.runner.withdraw(from: "dev-1", isReached: true)
        #expect(mac.owners.commands == ["dev-1 --owner", "dev-1 --forget"])
        #expect(try server.trusted().isEmpty)
        await mac.stop()
    }

    @Test func deviceThatLeftIsGoneFromAServerTheRelayDoesNotTell() async throws {
        let mac = try DevicesStand()
        let server = try await mac.add("dev-1")
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(server, paired))
        server.network.goDown()
        let connection = try await paired.phone.enter(paired.mac)
        await connection.ask(
            try .close(paired.room, phone: paired.phone.identity.relay, cryptography: SwiftCryptography())
        )
        #expect(await mac.isState { $0 == DevicesState() })
        #expect(try server.kept().isEmpty)
        #expect(mac.network.relay(in: .pair(paired.room))?.closure?.way == .left)
        await mac.stop()
    }

    @Test func listTheMacLostIsEmptiedOnEachServerThatConnects() async throws {
        let first = try DevicesStand()
        let server = try await first.add("dev-1")
        let old = try await first.pair()
        #expect(await first.isEventuallyIn(server, old))
        await first.disconnect(server)
        await first.stop()
        try first.folder.write("{", to: "devices.json")
        let mac = try await first.restarted()
        #expect(await mac.isState { $0.trouble == .listLost && $0.delivery?.owner == old.keys.owner.hex })
        #expect(try server.kept() == [old.keys.phone.hex])
        try await mac.connect(server)
        #expect(await eventually { try server.kept().isEmpty })
        _ = try await mac.settledCalls(of: server)
        let syncs = server.calls.count { $0 == "devices.sync" }
        await mac.disconnect(server)
        try await mac.connect(server)
        #expect(await eventually { server.calls.count { $0 == "devices.sync" } == syncs + 1 })
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(server, paired))
        #expect(try server.kept() == [paired.keys.phone.hex])
        #expect(try await mac.state.trouble == nil)
        await mac.stop()
    }

    @Test func renamedAndRemovedServersAreSoOnTheDevices() async throws {
        let mac = try DevicesStand()
        let (one, two) = (try await mac.add("dev-1"), try await mac.add("dev-2"))
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(one, paired))
        #expect(await mac.isEventuallyIn(two, paired))
        #expect(mac.machines.rename("dev-1", to: "build box") == nil)
        #expect(await mac.isState { $0.delivery?.servers.map(\.server.name) == ["build box", "dev-2"] })
        #expect(try await mac.isIn(one, paired))
        await mac.machines.remove("dev-2")
        #expect(await mac.isState { $0.delivery?.servers.map(\.server.name) == ["build box"] })
        #expect(await eventually { mac.network.relay(in: .pair(paired.room))?.servers?.count == 1 })
        let again = try #require(mac.owners.servers["dev-2"])
        try await mac.reinstall(again, as: again.hostId)
        mac.save(again)
        try await mac.connect(again)
        #expect(await mac.isEventuallyIn(again, paired))
        await mac.stop()
    }

    @Test(arguments: [true, false])
    func reinstalledServerIsKnownByItsNewKeys(hasNewId: Bool) async throws {
        let mac = try DevicesStand()
        let server = try await mac.add("dev-1")
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(server, paired))
        let old = try #require(try await mac.known(server))
        let id = hasNewId ? HostID(rawValue: "id-new") : server.hostId
        try await mac.reinstall(server, as: id)
        if hasNewId { mac.machines.takeNewHost(id, for: "dev-1") }
        try await mac.connect(server)
        #expect(await mac.isEventuallyIn(server, paired))
        let servers = try #require(try await mac.state.delivery).servers.map(\.server)
        #expect(servers.map(\.id) == [id.rawValue] && servers.map(\.name) == ["dev-1"])
        #expect(servers.first?.relay != old.relay && servers.first?.link != old.link)
        await mac.stop()
    }

    @Test(arguments: [true, false])
    func serversAwayStayOnTheDevices(listReads: Bool) async throws {
        let first = try DevicesStand()
        let (one, two) = (try await first.add("dev-1"), try await first.add("dev-2"))
        let paired = try await first.pair()
        #expect(await first.isEventuallyIn(one, paired))
        #expect(await first.isEventuallyIn(two, paired))
        await first.disconnect(one)
        await first.disconnect(two)
        let mac = try await first.restarted(reads: listReads)
        let three = try await mac.add("dev-3")
        #expect(await mac.isEventuallyIn(three, paired))
        #expect(
            try await Set(mac.state.delivery?.servers.map(\.server.name) ?? []) == ["dev-1", "dev-2", "dev-3"]
        )
        #expect(try await mac.isIn(one, paired))
        await mac.stop()
    }

    @Test func serverThatNamesTheHostOfAnotherGetsNothing() async throws {
        let mac = try DevicesStand()
        let server = try await mac.add("dev-1")
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(server, paired))
        let known = try await mac.known(server)
        let hostile = try await mac.add("hostile", connected: false)
        try await mac.reinstall(hostile, as: server.hostId)
        mac.machines.update("hostile") { $0.hostId = server.hostId.rawValue }
        try await mac.connect(hostile)
        _ = try await mac.pair()
        #expect(try await mac.settledCalls(of: hostile) == 0)
        #expect(!mac.owners.commands.contains("hostile --owner"))
        #expect(try await mac.known(server) == known)
        await mac.machines.remove("hostile")
        #expect(try await mac.known(server) == known)
        await mac.stop()
    }

    /// The Mac came to life from a copy: its list of devices is there, its keys are not.
    @Test func removedDevicesOfLostKeysAreForgottenByTheServers() async throws {
        let first = try DevicesStand()
        let server = try await first.add("dev-1")
        let old = try await first.pair()
        #expect(await first.isEventuallyIn(server, old))
        await first.disconnect(server)
        first.keys.lose()
        let mac = try await first.restarted()
        #expect(await mac.isState { $0.trouble == .keysLost && $0.delivery == nil })
        try await mac.connect(server)
        #expect(mac.owners.commands.isEmpty)
        _ = try await mac.call(.remove(device: old.id))
        #expect(await mac.isState { $0 == DevicesState() })
        #expect(mac.owners.commands == ["dev-1 --forget"])
        #expect(try server.kept().isEmpty)
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(server, paired))
        #expect(try server.kept() == [paired.keys.phone.hex])
        await mac.stop()
    }

    @Test func copyOfTheMacForgetsTheOldOneOnlyWhenTheUserRemovesItsDevice() async throws {
        let first = try DevicesStand()
        let (one, two) = (try await first.add("dev-1"), try await first.add("dev-2"))
        let (gone, stays) = (try await first.pair(), try await first.pair())
        for server in [one, two] {
            #expect(await first.isEventuallyIn(server, gone))
            #expect(await first.isEventuallyIn(server, stays))
        }
        await first.disconnect(one)
        _ = try await first.call(.remove(device: gone.id))
        #expect(await first.isState { $0.leaving.first?.untoldServers == ["dev-1"] })
        await first.disconnect(two)

        let copied = FakeDeviceKeys(copiedFrom: first.keys, to: "another Mac")
        let copy = try await first.restarted(keys: copied)
        #expect(await copy.isState { $0.trouble == .keysLost && $0.delivery == nil && $0.leaving.isEmpty })
        for server in [one, two] { try await copy.connect(server) }
        for server in [one, two] { _ = try await copy.settledCalls(of: server) }
        #expect(copy.owners.commands.isEmpty)
        #expect(try two.kept() == [stays.keys.phone.hex])

        _ = try await copy.call(.remove(device: stays.id))
        #expect(await eventually { copy.owners.commands.sorted() == ["dev-1 --forget", "dev-2 --forget"] })
        #expect(await eventually { try two.kept().isEmpty })
        await copy.stop()
    }

    @Test func appBringsItsServersTheDevicesAndTheDevicesItsServers() async throws {
        let harness = Harness()
        let mac = try DevicesStand { host in
            AppStore(services: harness.store.services, thisMac: host, commandShortcut: { _, _ in nil })
        }
        await mac.startApp()
        let (one, two) = (try await mac.add("dev-1"), try await mac.add("dev-2"))
        let paired = try await mac.pair()
        #expect(await mac.isEventuallyIn(one, paired))
        #expect(await mac.isEventuallyIn(two, paired))
        #expect(mac.machines.rename("dev-1", to: "build box") == nil)
        #expect(await mac.isState { $0.delivery?.servers.map(\.server.name) == ["build box", "dev-2"] })
        await mac.machines.remove("dev-2")
        #expect(await mac.isState { $0.delivery?.servers.map(\.server.name) == ["build box"] })
        mac.machines.takeNewHost(nil, for: "build box")
        #expect(await mac.isState { $0.delivery?.servers.isEmpty == true })
        await mac.stop()
        withExtendedLifetime(harness) {}
    }

    @Test func deviceReachesTheServerWithoutTheMacUntilItIsRemoved() async throws {
        let mac = try DevicesStand()
        let paired = try await mac.pair()
        let connection = try await paired.phone.enter(paired.mac)
        let toMac = try await paired.phone.call(paired.mac, paired.link, on: connection)
        var news = await toMac.events([.servers]).makeAsyncIterator()
        _ = try await news.next()
        let server = try await mac.add("dev-1")
        guard case .event(let event) = try await news.next(), case .servers(let servers) = event.body else {
            Issue.record("no servers")
            return
        }
        let seen = try #require(servers.first)
        #expect(await mac.isEventuallyIn(server, paired))
        let known = DeviceServer(id: "", name: seen.name, link: seen.link, relay: seen.relay)
        #expect(seen.name == "dev-1")
        let client = try await mac.call(known, from: paired, over: connection)
        _ = try await HostPower(client: client).status()

        await mac.disconnect(server)
        let asleep = try await mac.restarted()
        await asleep.stop()
        _ = try await HostPower(client: client).status()

        let awake = try await asleep.restarted()
        #expect(await awake.isState { $0.devices.count == 1 })
        _ = try await awake.call(.remove(device: paired.id))
        #expect(await eventually { await client.state == .disconnected })
        #expect(await eventually { try server.kept().isEmpty })
        #expect(try await paired.phone.enter(paired.mac).ended() == .refused(.closed))
        #expect(try await awake.state.leaving.map(\.untoldServers) == [["dev-1"]])
        await awake.stop()
    }

    @Test func twoMacsShareAServerAndADevice() async throws {
        let network = FakeRelayNetwork()
        let (one, two) = (try DevicesStand(network: network), try DevicesStand(network: network))
        let server = try await one.add("dev-1")
        let (first, second) = (try await one.pair(), try await two.pair())
        #expect(await one.isEventuallyIn(server, first))
        let theirs = try two.share(server)
        try await two.connect(theirs)
        #expect(await two.isEventuallyIn(theirs, second))
        #expect(try await one.known(server)?.link == two.known(theirs)?.link)
        _ = try await one.call(.remove(device: first.id))
        #expect(await one.isState { $0 == DevicesState() })
        #expect(try server.kept() == [second.keys.phone.hex])
        #expect(try await two.isIn(theirs, second))
        await one.stop()
        await two.stop()
    }
}
