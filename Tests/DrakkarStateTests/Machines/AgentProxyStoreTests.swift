import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The proxy of the agents: This Mac's setting and its import, the passwords, what This Mac's agents start with, and
/// what each server's host takes and checks.
@MainActor
@Suite(.hangGuard)
struct AgentProxyStoreTests {
    /// The proxies This Mac's check was asked through.
    final class CheckedProxies: Sendable {
        let list = Mutex<[AgentProxy?]>([])
    }

    /// Keychain in memory whose reads take the value, then wait at `gate`, as a read Keychain answers late.
    final class HeldKeychain: KeychainStore {
        let items = MemoryKeychain()
        let gate: Latch
        /// The reads that came, held or not.
        let reads = Mutex(0)

        init(gate: Latch) {
            self.gate = gate
        }

        func value(of account: String) async throws(KeychainError) -> String? {
            let value = try await items.value(of: account)
            reads.withLock { $0 += 1 }
            await gate.wait()
            return value
        }

        func contains(_ account: String) async throws(KeychainError) -> Bool {
            try await items.contains(account)
        }

        func store(_ value: String, for account: String) async throws(KeychainError) {
            try await items.store(value, for: account)
        }

        func remove(_ account: String) async throws(KeychainError) {
            try await items.remove(account)
        }

        func accounts() async throws(KeychainError) -> [String] {
            try await items.accounts()
        }
    }

    /// A store over a Claude Code folder whose `settings.json` holds `settings`, a Keychain in memory whose reads wait
    /// at `gate`, and a check that answers `checked`.
    @MainActor
    final class Bench {
        let folder: TempFolder
        let held: HeldKeychain
        /// What the Keychain holds, read at once.
        var keychain: MemoryKeychain { held.items }
        let machines: MachineStore
        let store: AgentProxyStore
        let host: LocalHost
        private(set) var saved: [MacProxySetting] = []
        private(set) var macChanges = 0
        private(set) var serverChanges: [String] = []
        let checked = CheckedProxies()

        init(settings: String?, gate: Latch = Latch(isOpen: true)) throws {
            held = HeldKeychain(gate: gate)
            folder = try TempFolder()
            if let settings {
                try Data(settings.utf8).write(to: folder.url.appending(path: "settings.json"))
            }
            host = LocalHost.inProcess()
            machines = MachineStore(thisMac: host)
            let checked = checked
            store = AgentProxyStore(
                machines: machines,
                services: AgentProxyServices(
                    keychain: held,
                    claudeFolder: folder.url,
                    readClaudeSettings: { [url = folder.url] in
                        try? Data(contentsOf: url.appending(path: "settings.json"))
                    },
                    check: { proxy in
                        checked.list.withLock { $0.append(proxy) }
                        return .reached(host: "api.anthropic.com", milliseconds: 1, throughProxy: proxy != nil)
                    }
                ),
                watcher: nil
            )
            store.save = { [weak self] in self?.saved.append($0) }
            store.onMacProxyChange = { [weak self] in self?.macChanges += 1 }
            store.onServerProxyChange = { [weak self] in self?.serverChanges.append($0) }
            machines.onRemove = { [weak store] in store?.removed($0) }
        }

        /// The variables This Mac's agents get from Drakkar.
        var variables: [String: String] { store.macProxy?.variables ?? [:] }
    }

    /// A server's host in this process with its Claude Code set up in `folder`, as a server's daemon has it.
    @MainActor
    struct ProxyServer {
        let name: String
        let client: HostClient
        let hostId: HostID
        let setup: ClaudeSetup
        private let host: LocalHost

        struct Link: ServerLink {
            let client: HostClient
            func start() async {}
            func reconnectNow() async {}
            func stop() async {}
        }

        init(adding machines: MachineStore, named name: String, in folder: URL) async throws {
            self.name = name
            let folders = ClaudeSetupFolders(
                root: folder.appending(path: "claude"),
                secrets: folder.appending(path: "secrets"),
                home: folder.path(percentEncoded: false),
                machine: "test"
            )
            let made = Mutex<ClaudeSetup?>(nil)
            host = LocalHost.inProcess(claudeSetup: { platform in
                let setup = ClaudeSetup(folders: folders, platform: platform, hostEnvironment: [:])
                made.withLock { $0 = setup }
                return setup
            })
            client = HostClient(
                identity: HostClient.Identity(
                    build: "test",
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                )
            )
            let result = try await client.connect(over: await host.connect())
            hostId = result.hostId
            setup = try #require(made.withLock { $0 })
            var saved = SavedServer(name: name, address: "dev@\(name)", setupFinished: true)
            saved.hostId = result.hostId.rawValue
            machines.add(saved, link: Link(client: client))
        }

        func answer(_ machines: MachineStore) {
            machines.noteReached(name, ServerReach(hostId: hostId, home: URL(filePath: "/home/dev")))
        }

        /// The proxy the host keeps for its agents.
        var kept: AgentProxy? { setup.proxyKeeper.kept() }
    }

    @Test("The first start takes the proxy of Claude Code's settings into Custom, its password into Keychain, once")
    func importsOnce() async throws {
        let bench = try Bench(
            settings: #"{"env":{"HTTPS_PROXY":"http://me:s3cret@proxy.example:3128","NO_PROXY":"corp,localhost"}}"#
        )
        await bench.store.start(nil)
        let imported = MacProxySetting(
            mode: .custom,
            fields: AgentProxyFields(address: "http://proxy.example:3128", user: "me", bypass: "corp"),
            imported: true
        )
        #expect(bench.store.mac == imported)
        #expect(bench.saved == [imported])
        #expect(await eventually { try await bench.keychain.value(of: MacAgentProxy.macAccount) == "s3cret" })
        #expect(bench.variables["HTTPS_PROXY"] == "http://me:s3cret@proxy.example:3128")
        #expect(bench.variables["NO_PROXY"] == "corp,127.0.0.1,localhost")
        // The first edit takes the mark off.
        bench.store.setMac(fields: imported.fields, password: "new")
        #expect(bench.store.mac.imported == false)
        #expect(await eventually { try await bench.keychain.value(of: MacAgentProxy.macAccount) == "new" })
        #expect(bench.macChanges == 1)

        // A later start keeps what is saved, even with another proxy in Claude Code's settings.
        let again = try Bench(settings: #"{"env":{"HTTPS_PROXY":"http://other:1"}}"#)
        try await again.keychain.store("kept", for: MacAgentProxy.macAccount)
        await again.store.start(imported)
        #expect(again.saved.isEmpty)
        #expect(again.store.macPassword == "kept")
        #expect(again.variables["HTTPS_PROXY"] == "http://me:kept@proxy.example:3128")
        #expect(again.store.claudeSettingsProxy == AgentProxy(address: "http://other:1"))
    }

    @Test("Without an HTTP proxy in Claude Code's settings the first start saves None and Drakkar sets none")
    func noneWithoutProxy() async throws {
        let bench = try Bench(settings: #"{"env":{"ALL_PROXY":"socks5://s:1080"}}"#)
        await bench.store.start(nil)
        #expect(bench.saved == [MacProxySetting()])
        #expect(bench.store.mac.mode == .none)
        #expect(bench.variables.isEmpty)
        // None checks the way the agents go: their own settings', here none.
        bench.store.check(.thisMac)
        #expect(await eventually { bench.store.checks[.thisMac] != .checking && bench.store.checks[.thisMac] != nil })
        #expect(bench.checked.list.withLock { $0 } == [nil])
    }

    @Test("Modes and fields of This Mac set its variables and tell the app; an unusable address sets none")
    func macChanges() async throws {
        let bench = try Bench(settings: nil)
        await bench.store.start(MacProxySetting())
        bench.store.setMac(fields: AgentProxyFields(address: "http://p:1"), password: "")
        #expect(bench.variables.isEmpty)
        bench.store.setMacMode(.custom)
        #expect(bench.variables["HTTP_PROXY"] == "http://p:1")
        #expect(bench.macChanges == 1)
        bench.store.setMac(fields: AgentProxyFields(address: "socks5://p:1"), password: "")
        #expect(bench.variables.isEmpty)
        #expect(bench.macChanges == 2)
        bench.store.setMacMode(.none)
        #expect(bench.macChanges == 2)
        #expect(bench.saved.last?.mode == MacProxyMode.none)
    }

    @Test("A server gets its proxy when it answers and as it changes; its host keeps it and checks it from there")
    func servers() async throws {
        let bench = try Bench(settings: #"{"env":{"HTTPS_PROXY":"http://from-settings:2"}}"#)
        bench.machines.start()
        let server = try await ProxyServer(adding: bench.machines, named: "dev-1", in: bench.folder.url)
        await bench.store.start(MacProxySetting(mode: .custom, fields: AgentProxyFields(address: "http://127.0.0.1:9")))
        #expect(bench.store.checkState(of: .server("dev-1")) == .waitsForConnection)
        server.answer(bench.machines)
        bench.store.reachChanged()
        #expect(await eventually { server.kept == AgentProxy(address: "http://127.0.0.1:9") })
        #expect(bench.store.resolved(ofServer: "dev-1").source == .macCustom)
        // Nothing listens there: the check from the server says so.
        let failed = await eventuallyRead { () -> AgentProxyCheck? in
            guard case .checked(let result, _) = bench.store.checkState(of: .server("dev-1")) else { return nil }
            return result
        }
        #expect(failed == .unreachable(endpoint: "127.0.0.1:9"))
        #expect(bench.serverChanges.isEmpty)

        // This Mac on None: Same as This Mac is the proxy of its Claude Code settings.
        bench.store.setMacMode(.none)
        #expect(await eventually { server.kept == AgentProxy(address: "http://from-settings:2") })
        #expect(bench.store.resolved(ofServer: "dev-1").source == .claudeSettings)
        // The host keeps it before its answer reaches the store, which tells the change after.
        #expect(await eventually { bench.serverChanges == ["dev-1"] })

        // The server's own Custom, its password in Keychain under the server's key.
        bench.store.setServerMode("dev-1", .custom)
        bench.store.setServer("dev-1", fields: AgentProxyFields(address: "http://own:3", user: "u"), password: "pw")
        let own = AgentProxy(address: "http://own:3", user: "u", password: "pw")
        #expect(await eventually { server.kept == own })
        let key = try #require(bench.machines.server(named: "dev-1")?.proxy?.passwordKey)
        #expect(await eventually { (try? await bench.keychain.value(of: MacAgentProxy.serverAccount(key))) == "pw" })

        // The two changes went in one turn: each send takes what is current, so the host took the new one once.
        #expect(await eventually { bench.serverChanges == ["dev-1", "dev-1"] })

        // None: the host forgets it, and its agents go by its own environment.
        bench.store.setServerMode("dev-1", .none)
        #expect(await eventually { server.kept == nil && bench.serverChanges.count == 3 })

        // A removed server's password leaves Keychain.
        await bench.machines.remove("dev-1")
        bench.store.reachChanged()
        #expect(await eventually { (try? await bench.keychain.value(of: MacAgentProxy.serverAccount(key))) == nil })
        bench.store.stop()
        await bench.machines.stop()
    }

    @Test("A server that answers while the passwords are read gets its proxy with its password once they are")
    func answersDuringPasswordRead() async throws {
        let gate = Latch()
        let bench = try Bench(settings: nil, gate: gate)
        bench.machines.start()
        let server = try await ProxyServer(adding: bench.machines, named: "dev-1", in: bench.folder.url)
        let fields = AgentProxyFields(address: "http://own:3", user: "u")
        bench.machines.update("dev-1") {
            $0.proxy = ServerProxySetting(mode: .custom, fields: fields, passwordKey: "k")
        }
        try await bench.keychain.store("pw", for: MacAgentProxy.serverAccount("k"))
        await bench.store.start(MacProxySetting())
        // The server's password is being read when its host answers.
        #expect(await eventually { bench.held.reads.withLock { $0 } == 1 })
        server.answer(bench.machines)
        bench.store.reachChanged()
        gate.open()
        #expect(await eventually { server.kept == AgentProxy(address: "http://own:3", user: "u", password: "pw") })
        bench.store.stop()
        await bench.machines.stop()
    }

    @Test("A setup gives the server its proxy in the server's own queue and goes on once its host took it")
    func setupGives() async throws {
        let bench = try Bench(settings: nil)
        bench.machines.start()
        let server = try await ProxyServer(adding: bench.machines, named: "dev-1", in: bench.folder.url)
        await bench.store.start(MacProxySetting(mode: .custom, fields: AgentProxyFields(address: "http://mac:1")))
        // Before its host answers in the list, as a setup has it.
        await bench.store.give("dev-1", through: server.client)
        #expect(server.kept == AgentProxy(address: "http://mac:1"))
        server.answer(bench.machines)
        bench.store.reachChanged()
        bench.store.setServerMode("dev-1", .none)
        // After the change sent before it.
        await bench.store.give("dev-1", through: server.client)
        #expect(server.kept == nil)
        bench.store.stop()
        await bench.machines.stop()
    }

    @Test("An address with a user and password keeps neither: they go to User and to Keychain")
    func credentialsOutOfAddress() async throws {
        let bench = try Bench(settings: nil)
        bench.machines.start()
        _ = try await ProxyServer(adding: bench.machines, named: "dev-1", in: bench.folder.url)
        await bench.store.start(MacProxySetting(mode: .custom))
        bench.store.setMac(fields: AgentProxyFields(address: "http://me:s3cret@p.example:1"), password: "")
        #expect(bench.store.mac.fields == AgentProxyFields(address: "http://p.example:1", user: "me"))
        #expect(bench.saved.last?.fields.address == "http://p.example:1")
        #expect(bench.store.macPassword == "s3cret")
        #expect(await eventually { try await bench.keychain.value(of: MacAgentProxy.macAccount) == "s3cret" })
        #expect(bench.variables["HTTP_PROXY"] == "http://me:s3cret@p.example:1")

        bench.store.setServer("dev-1", fields: AgentProxyFields(address: "http://u:pw@own:3"), password: "")
        let setting = try #require(bench.machines.server(named: "dev-1")?.proxy)
        #expect(setting.fields == AgentProxyFields(address: "http://own:3", user: "u"))
        let key = try #require(setting.passwordKey)
        #expect(await eventually { (try? await bench.keychain.value(of: MacAgentProxy.serverAccount(key))) == "pw" })
        bench.store.stop()
        await bench.machines.stop()
    }

    @Test("A server removed while it does not answer takes its password out of Keychain")
    func removedOffline() async throws {
        let bench = try Bench(settings: nil)
        bench.machines.start()
        _ = try await ProxyServer(adding: bench.machines, named: "dev-2", in: bench.folder.url)
        await bench.store.start(MacProxySetting())
        bench.store.setServer("dev-2", fields: AgentProxyFields(address: "http://own:3", user: "u"), password: "pw")
        let account = MacAgentProxy.serverAccount(
            try #require(bench.machines.server(named: "dev-2")?.proxy?.passwordKey)
        )
        #expect(await eventually { (try? await bench.keychain.value(of: account)) == "pw" })
        await bench.machines.remove("dev-2")
        #expect(await eventually { (try? await bench.keychain.value(of: account)) == nil })
        bench.store.stop()
        await bench.machines.stop()
    }
}
