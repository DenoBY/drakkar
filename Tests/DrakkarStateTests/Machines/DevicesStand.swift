import DrakkarCore
import DrakkarHost
import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

nonisolated private struct RelayedPlatform: HostPlatform {
    let relay: any RelayNetwork
    let system = HostSystem(os: "test", arch: "test")
    let log = DrakkarLog.silent
    let processes: any ProcessRunner = TestProcesses()
    let watcher: (any FolderWatcher)? = nil

    func trash(_ item: URL) throws {
        throw CocoaError(.featureUnsupported)
    }
}

@MainActor
final class DevicesStand {
    @MainActor
    final class Server {
        let name: String
        var folder: TempFolder
        let client = DevicesStand.client()
        let log = HostCallLog()
        let network: FakeRelayNetwork
        fileprivate(set) var hostId: HostID
        fileprivate(set) var engine: HostEngine

        fileprivate init(_ name: String, on network: FakeRelayNetwork) throws {
            self.name = name
            self.network = FakeRelayNetwork(beside: network)
            folder = try TempFolder()
            hostId = HostID(rawValue: "id-\(name)")
            engine = DevicesStand.server(hostId, in: folder, on: self.network)
        }

        fileprivate init(sharing other: Server) {
            (name, folder, hostId, engine) = (other.name, other.folder, other.hostId, other.engine)
            network = other.network
        }

        var files: ServerDeviceFiles { ServerDeviceFiles(folder: folder.url) }
        var calls: [String] { log.sent.map(\.method).filter { $0.hasPrefix("devices.") } }

        private struct File: Decodable {
            struct Mac: Decodable {
                struct Device: Decodable { let relay: String }
                let owner: String
                let devices: [Device]
            }
            let macs: [Mac]
        }

        private func macs() throws -> [File.Mac] {
            let file = folder.url.appending(path: "trusted-macs.json")
            guard let data = try? Data(contentsOf: file) else { return [] }
            return try JSONDecoder().decode(File.self, from: data).macs
        }

        func kept() throws -> [String] { try macs().flatMap(\.devices).map(\.relay) }
        func trusted() throws -> [String] { try macs().map(\.owner) }
    }

    final class Owners: ServerOwners {
        var servers: [String: Server] = [:]
        var failing: Set<String> = []
        var answers: [String: ServerDeviceKeys] = [:]
        var trustGate = Latch(isOpen: true)
        private(set) var commands: [String] = []

        func trust(_ owner: String, on server: String) async throws(ServerOwnerFailure) -> ServerDeviceKeys {
            guard let keys = try await run("--owner", owner, on: server) else {
                throw ServerOwnerFailure(sentence: "no keys")
            }
            return answers[server] ?? keys
        }

        func forget(_ owner: String, on server: String) async throws(ServerOwnerFailure) {
            _ = try await run("--forget", owner, on: server)
        }

        private func run(
            _ flag: String,
            _ owner: String,
            on name: String
        ) async throws(ServerOwnerFailure) -> ServerDeviceKeys? {
            commands.append("\(name) \(flag)")
            if flag == "--owner" { await trustGate.wait() }
            guard !failing.contains(name), let server = servers[name],
                let command = ServerDevicesCommand(arguments: [flag, owner])
            else { throw ServerOwnerFailure(sentence: "\(name) fails") }
            do {
                return try await command.run(in: server.files)
            } catch {
                throw ServerOwnerFailure(sentence: ErrorText.of(error))
            }
        }
    }

    private struct Link: ServerLink {
        let client: HostClient
        func start() async {}
        func reconnectNow() async {}
        func stop() async {}
    }

    struct Paired {
        let phone: PhoneStandIn
        let mac: PairedMac
        let link: String
        let keys: PairKeys

        var room: RoomNumber { keys.room(SwiftCryptography()) }
        var id: String { room.hex }
    }

    let network: FakeRelayNetwork
    let keys: FakeDeviceKeys
    let folder: TempFolder
    let engine: HostEngine
    let machines: MachineStore
    let runner: ServerDevicesRunner
    let pauses: HeldPausesOfLinks
    let owners = Owners()
    private let events = MachineEvents()
    private let app: AppStore?

    init(
        network: FakeRelayNetwork = FakeRelayNetwork(),
        keys: FakeDeviceKeys = FakeDeviceKeys(),
        folder: TempFolder? = nil,
        app makeApp: ((LocalHost) -> AppStore)? = nil
    ) throws {
        let folder = try folder ?? TempFolder()
        self.network = network
        self.keys = keys
        self.folder = folder
        let engine = HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "mac"), build: "test"),
            platform: RelayedPlatform(relay: network),
            storage: .inFolder(folder.url, log: .silent),
            adapters: Self.adapters,
            devices: DeviceParts(
                own: OwnDevices(keys: keys, machine: keys.machine, machineName: { "Mac" }),
                proxy: { nil }
            ),
            seams: Self.seams
        )
        self.engine = engine
        let host = LocalHost(hostId: HostID(rawValue: "mac"), build: "test") { await engine.connectInMemory() }
        app = makeApp?(host)
        machines = app?.machines ?? MachineStore(thisMac: host)
        let pauses = HeldPausesOfLinks()
        self.pauses = pauses
        runner =
            app?.serverDevices ?? ServerDevicesRunner(machines: machines, pause: { await pauses.pause($0) })
        runner.owners = owners
        guard app == nil else { return }
        let runner = runner
        events.reach = { runner.reachChanged() }
        events.renamed = { runner.renamed($0, to: $1) }
        events.removed = { server in server.hostId.map { runner.left(HostID(rawValue: $0)) } }
        events.replaced = { runner.left($0) }
        machines.delegate = events
        machines.start()
        runner.start()
    }

    func restarted(reads: Bool = true, keys other: FakeDeviceKeys? = nil) async throws -> DevicesStand {
        await stop()
        let again = try DevicesStand(network: network, keys: other ?? keys, folder: folder)
        for server in owners.servers.values.sorted(by: { $0.name < $1.name }) {
            again.owners.servers[server.name] = server
            if reads { again.save(server) }
        }
        return again
    }

    func startApp() async {
        await app?.start(launchDirectory: nil)
    }

    func stop() async {
        app?.stopBackgroundWork()
        runner.stop()
        await machines.stop()
        await engine.stop()
    }

    nonisolated private static var seams: HostEngine.TestSeams {
        var links = DeviceLinkSeams()
        links.address = RelayAddress(host: FakeRelay.address)
        links.pause = { _ in try? await Task.sleep(for: .seconds(3600)) }
        return HostEngine.TestSeams(liveSessions: { AsyncStream { _ in } }, devices: links)
    }

    nonisolated private static var adapters: HostAgentAdapters {
        let missing = FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)")
        return AgentUnderTest.claude.adapters(claude: ClaudeFolders(root: missing), registry: AgentRegistry([]))
    }

    nonisolated fileprivate static func server(
        _ hostId: HostID,
        in folder: TempFolder,
        on network: FakeRelayNetwork
    ) -> HostEngine {
        HostEngine.serverForTests(
            identity: HostEngine.Identity(hostId: hostId, build: "test"),
            platform: RelayedPlatform(relay: network),
            storage: .inMemory,
            adapters: adapters,
            devices: DeviceParts(trusted: ServerDeviceFiles(folder: folder.url), proxy: { nil }),
            seams: seams
        )
    }

    nonisolated fileprivate static func client() -> HostClient {
        HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
    }

    func add(_ name: String, connected: Bool = true) async throws -> Server {
        let server = try Server(name, on: network)
        owners.servers[name] = server
        save(server)
        if connected { try await connect(server) }
        return server
    }

    func share(_ server: Server) throws -> Server {
        let shared = Server(sharing: server)
        owners.servers[server.name] = shared
        save(shared)
        return shared
    }

    func save(_ server: Server) {
        var saved = SavedServer(name: server.name, address: "dev@\(server.name)")
        saved.hostId = server.hostId.rawValue
        machines.add(saved, link: Link(client: server.client))
    }

    func connect(_ server: Server, as name: String? = nil) async throws {
        let transport = await server.engine.connectInMemory(as: .socket)
        try await server.client.connect(over: server.log.wrap(transport))
        machines.noteReached(name ?? server.name, ServerReach(hostId: server.hostId, home: URL(filePath: "/home/dev")))
    }

    func disconnect(_ server: Server) async {
        machines.noteUnreached(server.name)
        await server.client.disconnect()
    }

    func reinstall(_ server: Server, as hostId: HostID? = nil) async throws {
        await disconnect(server)
        server.folder = try TempFolder()
        if let hostId { server.hostId = hostId }
        await restart(server)
    }

    func restart(_ server: Server) async {
        await server.engine.stop()
        server.engine = Self.server(server.hostId, in: server.folder, on: server.network)
    }

    func call<Answer: Codable & Sendable>(_ call: DeviceCall, as _: Answer.Type = DevicesState.self) async throws
        -> Answer
    {
        try await machines.thisMac.client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }

    var state: DevicesState {
        get async throws { try await call(.list) }
    }

    func isState(_ matches: (DevicesState) -> Bool) async -> Bool {
        await eventually { matches(try await state) }
    }

    func phone() throws -> PhoneStandIn {
        try PhoneStandIn { [network] room in
            try await network.open(RelayAddress(host: FakeRelay.address), room: room, through: nil)
        }
    }

    func pair() async throws -> Paired {
        let link = try await call(.begin, as: DeviceCode.self).link.revealed
        let phone = try phone()
        async let answer = phone.pair(with: link)
        let request = try #require(
            await eventuallyRead { () -> UUID? in
                guard case .asking(let request, phone.code, _, _, _) = try await state.pairing else { return nil }
                return request
            }
        )
        _ = try await call(.connect(request: request))
        let mac = try await answer.get()
        return Paired(phone: phone, mac: mac, link: link, keys: phone.keys(with: mac))
    }

    func known(_ server: Server) async throws -> DeviceServer? {
        try await state.delivery?.servers.map(\.server).first { $0.id == server.hostId.rawValue }
    }

    func settledCalls(of server: Server) async throws -> Int {
        var count = -1
        while count != server.calls.count {
            count = server.calls.count
            for _ in 0..<50 { _ = try await state }
        }
        return count
    }

    func isIn(_ server: Server, _ paired: Paired) async throws -> Bool {
        guard let known = try await known(server), let key = SigningPublicKey(hex: known.relay) else { return false }
        return network.relay(in: .pair(paired.room))?.isMember(key) == true
    }

    func isEventuallyIn(_ server: Server, _ paired: Paired) async -> Bool {
        await eventually { try await isIn(server, paired) }
    }

    func call(_ server: DeviceServer, from paired: Paired, over connection: PhoneRelayConnection) async throws
        -> HostClient
    {
        let client = DeviceStand.client()
        let peer = LinkPeer(
            link: try #require(AgreementPublicKey(hex: server.link)),
            relay: try #require(SigningPublicKey(hex: server.relay))
        )
        try await client.connect(over: try await connection.openChannel(to: peer))
        return client
    }
}
