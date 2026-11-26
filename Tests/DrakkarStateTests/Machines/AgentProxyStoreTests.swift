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

/// The proxy of the agents: This Mac's setting and its import, the passwords, the variables of its launchers, and
/// what each server's host takes and checks.
@MainActor
@Suite(.hangGuard)
struct AgentProxyStoreTests {
    /// The proxies This Mac's check was asked through.
    final class CheckedProxies: Sendable {
        let list = Mutex<[AgentProxy?]>([])
    }

    /// A store over a Claude Code folder whose `settings.json` holds `settings`, a Keychain in memory and a check
    /// that answers `checked`.
    @MainActor
    final class Bench {
        let folder: TempFolder
        let keychain = MemoryKeychain()
        let variables = AgentProxyVariables()
        let machines: MachineStore
        let store: AgentProxyStore
        let host: LocalHost
        private(set) var saved: [MacProxySetting] = []
        private(set) var macChanges = 0
        private(set) var serverChanges: [String] = []
        let checked = CheckedProxies()

        init(settings: String?) throws {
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
                    keychain: keychain,
                    claudeFolder: folder.url,
                    readClaudeSettings: { [url = folder.url] in try? Data(contentsOf: url.appending(path: "settings.json")) },
                    check: { proxy in
                        checked.list.withLock { $0.append(proxy) }
                        return .reached(milliseconds: 1, throughProxy: proxy != nil)
                    },
                    variables: variables
                ),
                watcher: nil
            )
            store.save = { [weak self] in self?.saved.append($0) }
            store.onMacProxyChange = { [weak self] in self?.macChanges += 1 }
            store.onServerProxyChange = { [weak self] in self?.serverChanges.append($0) }
        }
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
        #expect(try await bench.keychain.value(of: MacAgentProxy.macAccount) == "s3cret")
        #expect(bench.variables.value["HTTPS_PROXY"] == "http://me:s3cret@proxy.example:3128")
        #expect(bench.variables.value["NO_PROXY"] == "corp,127.0.0.1,localhost")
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
        #expect(again.variables.value["HTTPS_PROXY"] == "http://me:kept@proxy.example:3128")
        #expect(again.store.claudeSettingsProxy == AgentProxy(address: "http://other:1"))
    }

    @Test("Without an HTTP proxy in Claude Code's settings the first start saves None and Drakkar sets none")
    func noneWithoutProxy() async throws {
        let bench = try Bench(settings: #"{"env":{"ALL_PROXY":"socks5://s:1080"}}"#)
        await bench.store.start(nil)
        #expect(bench.saved == [MacProxySetting()])
        #expect(bench.store.mac.mode == .none)
        #expect(bench.variables.value.isEmpty)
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
        #expect(bench.variables.value.isEmpty)
        bench.store.setMacMode(.custom)
        #expect(bench.variables.value["HTTP_PROXY"] == "http://p:1")
        #expect(bench.macChanges == 1)
        bench.store.setMac(fields: AgentProxyFields(address: "socks5://p:1"), password: "")
        #expect(bench.variables.value.isEmpty)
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
        #expect(bench.serverChanges == ["dev-1"])

        // The server's own Custom, its password in Keychain under the server's key.
        bench.store.setServerMode("dev-1", .custom)
        bench.store.setServer("dev-1", fields: AgentProxyFields(address: "http://own:3", user: "u"), password: "pw")
        let own = AgentProxy(address: "http://own:3", user: "u", password: "pw")
        #expect(await eventually { server.kept == own })
        let key = try #require(bench.machines.server(named: "dev-1")?.proxy?.passwordKey)
        #expect(await eventually { (try? await bench.keychain.value(of: MacAgentProxy.serverAccount(key))) == "pw" })

        // The two changes went in one turn: each send takes what is current, so the host took the new one once.
        #expect(bench.serverChanges == ["dev-1", "dev-1"])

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
}
