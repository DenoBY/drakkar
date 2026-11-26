import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// What the proxy of the agents takes from the app.
package struct AgentProxyServices: Sendable {
    /// The passwords of the proxies: This Mac's under ``MacAgentProxy/macAccount``, each server's under
    /// ``MacAgentProxy/serverAccount(_:)``.
    package var keychain: any KeychainStore
    /// This Mac's Claude Code folder, whose `settings.json` is followed.
    package var claudeFolder: URL
    /// Reads that `settings.json`; `nil` when there is none.
    package var readClaudeSettings: @Sendable () async -> Data?
    /// Asks the host the agents talk to from This Mac through a proxy, `nil` for none.
    package var check: @Sendable (AgentProxy?) async -> AgentProxyCheck

    package init(
        keychain: any KeychainStore,
        claudeFolder: URL,
        readClaudeSettings: @escaping @Sendable () async -> Data?,
        check: @escaping @Sendable (AgentProxy?) async -> AgentProxyCheck
    ) {
        self.keychain = keychain
        self.claudeFolder = claudeFolder
        self.readClaudeSettings = readClaudeSettings
        self.check = check
    }

    /// The `settings.json` of ``claudeFolder``.
    var claudeSettings: URL {
        claudeFolder.appending(path: "settings.json", directoryHint: .notDirectory)
    }
}

/// A machine whose agents' proxy Settings › Proxy shows.
package enum ProxyMachine: Hashable, Sendable {
    case thisMac
    /// A server, by its name.
    case server(String)
}

/// Where a check of a machine's proxy stands.
package enum AgentProxyCheckState: Hashable, Sendable {
    /// It runs.
    case checking
    /// It ended with `result` at `at`.
    case checked(AgentProxyCheck, at: Date)
    /// The server does not answer: Drakkar checks once it does.
    case waitsForConnection
}

/// The proxy every machine's agents start with: This Mac's in Drakkar's settings, each server's in the machine list,
/// the passwords in Keychain; what each server gets, sent to its host; and the checks.
///
/// This Mac's proxy (``macProxy``) goes to the agents' adapters, which give it to their agents, and
/// ``onMacProxyChange`` has the app write their files again. A server gets its proxy (``resolved(ofServer:)``) once the
/// passwords are read, when it connects and whenever that changes, This Mac's Claude Code settings included, which
/// the store follows; one send to a server at a time. Its host keeps it, and Drakkar checks it from there. Agents at
/// work keep the proxy they started with.
@MainActor
@Observable
package final class AgentProxyStore {
    /// This Mac's setting.
    package private(set) var mac = MacProxySetting()
    /// The password of This Mac's Custom.
    package private(set) var macPassword = ""
    /// The HTTP or HTTPS proxy of This Mac's Claude Code settings, `nil` without one.
    package private(set) var claudeSettingsProxy: AgentProxy?
    /// The last check of each machine, as it stands.
    package private(set) var checks: [ProxyMachine: AgentProxyCheckState] = [:]
    /// The passwords of the servers' Custom, by their setting's ``ServerProxySetting/passwordKey``.
    private var serverPasswords: [String: String] = [:]

    /// Saves This Mac's setting in Drakkar's settings.
    @ObservationIgnored package var save: (MacProxySetting) -> Void = { _ in }
    /// Told after This Mac's proxy changed, ``macProxy`` already the new one: the app writes the agent files again.
    @ObservationIgnored package var onMacProxyChange: (() -> Void)?
    /// Told with a server's name once its host took the proxy after a change of it, the user's or of This Mac's Claude
    /// Code settings, when it is not the one the host took before: an install of Claude Code that failed for the
    /// proxy goes again.
    @ObservationIgnored package var onServerProxyChange: ((String) -> Void)?

    @ObservationIgnored private let machines: MachineStore
    @ObservationIgnored private let services: AgentProxyServices
    @ObservationIgnored private let watcher: (any FolderWatcher)?
    @ObservationIgnored private let now: () -> Date
    /// What each server's host took last, by name, `.some(nil)` for none: a server that took nothing yet this run has
    /// no entry.
    @ObservationIgnored private var delivered: [String: AgentProxy?] = [:]
    /// The send under way to each server, by name: one at a time, the next sends what is current then.
    @ObservationIgnored private var sending: [String: Task<Void, Never>] = [:]
    /// The check under way on each machine.
    @ObservationIgnored private var checking: [ProxyMachine: Task<Void, Never>] = [:]
    /// The servers that answered when last looked, by name.
    @ObservationIgnored private var reached: Set<String> = []
    /// The password key of each server, by name: a removed server's password goes from Keychain.
    @ObservationIgnored private var passwordKeys: [String: String] = [:]
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var isStarted = false
    /// Whether the servers' passwords are read: only then a server gets its proxy, which would go without them.
    @ObservationIgnored private var isReady = false
    /// The reading of the servers' passwords after the start.
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Counts the changes of This Mac's password: a read from Keychain that a newer one overtook is dropped.
    @ObservationIgnored private var macPasswordVersion = 0
    /// What ``macProxy`` was when the app was last told.
    @ObservationIgnored private var appliedMacProxy: AgentProxy?
    /// The last change of Keychain: they go one at a time, in the order they were made.
    @ObservationIgnored private var keeping: Task<Void, Never>?

    private static let log = DrakkarLog(.machines)

    /// - Parameters:
    ///   - machines: The servers, their settings and their clients.
    ///   - services: Keychain, This Mac's Claude Code folder, its check and the variables of its launchers.
    ///   - watcher: Follows This Mac's Claude Code folder; `nil` reads its settings only at the start.
    ///   - now: The current moment, for when a check ended.
    package init(
        machines: MachineStore,
        services: AgentProxyServices,
        watcher: (any FolderWatcher)?,
        now: @escaping () -> Date = Date.init
    ) {
        self.machines = machines
        self.services = services
        self.watcher = watcher
        self.now = now
    }

    // MARK: - Start

    /// Takes This Mac's setting from Drakkar's settings, on the first start the proxy of its Claude Code settings, and
    /// reads its password; then follows its Claude Code settings, reads the servers' passwords once the servers are
    /// loaded, and sends each server that answers its proxy.
    ///
    /// - Parameter setting: This Mac's setting in Drakkar's settings; `nil` before the first start of the feature.
    package func start(_ setting: MacProxySetting?) async {
        guard !isStarted else { return }
        isStarted = true
        claudeSettingsProxy = await readClaudeSettingsProxy()
        if let setting {
            mac = setting
            // Read on None too: a switch to Custom takes it at once.
            if !setting.fields.user.isEmpty { await loadMacPassword() }
        } else {
            await importClaudeSettingsProxy()
        }
        applyMac(notify: false)
        follow()
        loading = Task { [weak self] in
            await self?.machines.serversLoaded()
            await self?.loadServerPasswords()
            // Re-check after await: stopped meanwhile, nothing goes.
            guard let self, isStarted else { return }
            isReady = true
            // The servers that answered while the passwords were read get theirs now.
            reachChanged()
        }
    }

    /// Stops following and sending, before the app quits.
    package func stop() {
        isStarted = false
        isReady = false
        loading?.cancel()
        loading = nil
        watching?.cancel()
        watching = nil
        for task in Array(sending.values) + Array(checking.values) { task.cancel() }
        sending = [:]
        checking = [:]
    }

    /// The setting on the first start: Custom with the proxy of This Mac's Claude Code settings, marked imported, else
    /// None; once for the life of Drakkar's settings.
    private func importClaudeSettingsProxy() async {
        guard let found = claudeSettingsProxy else {
            mac = MacProxySetting()
            save(mac)
            return
        }
        mac = MacProxySetting(mode: .custom, fields: AgentProxyFields(found), imported: true)
        macPassword = found.password
        macPasswordVersion += 1
        save(mac)
        if !found.password.isEmpty { keep(found.password, for: MacAgentProxy.macAccount) }
    }

    /// Reads This Mac's password from Keychain.
    ///
    /// - Returns: Whether it was taken: a password typed or a setting taken meanwhile is newer.
    @discardableResult
    private func loadMacPassword() async -> Bool {
        let version = macPasswordVersion
        let password = await MacAgentProxy.password(of: MacAgentProxy.macAccount, in: services.keychain)
        // Re-check after await: a newer password wins over the one read.
        guard version == macPasswordVersion else { return false }
        macPassword = password
        return true
    }

    private func loadServerPasswords() async {
        for server in machines.servers {
            guard let setting = server.proxy, let key = setting.passwordKey else { continue }
            passwordKeys[server.name] = key
            guard serverPasswords[key] == nil, !setting.fields.user.isEmpty else { continue }
            let password = await MacAgentProxy.password(of: MacAgentProxy.serverAccount(key), in: services.keychain)
            // Re-check after await: a password typed meanwhile is newer, and a removed server's is gone.
            guard serverPasswords[key] == nil, passwordKeys.values.contains(key) else { continue }
            serverPasswords[key] = password
        }
    }

    // MARK: - What each machine gets

    /// This Mac's Custom with its password.
    package var macCustom: AgentProxy {
        mac.fields.proxy(password: macPassword)
    }

    /// The proxy This Mac's agents start with from Drakkar; `nil` leaves them theirs.
    package var macProxy: AgentProxy? {
        AgentProxyResolution.mac(mode: mac.mode, custom: macCustom)
    }

    /// What This Mac's agents use: Drakkar's, else on None the one of its Claude Code settings; what This Mac's check
    /// goes through.
    package var macAgentsProxy: AgentProxy? {
        mac.mode == .none ? claudeSettingsProxy : macProxy
    }

    /// The server's setting; Same as This Mac when it has none.
    package func setting(ofServer name: String) -> ServerProxySetting {
        machines.server(named: name)?.proxy ?? ServerProxySetting()
    }

    /// The password of the server's Custom.
    package func password(ofServer name: String) -> String {
        setting(ofServer: name).passwordKey.flatMap { serverPasswords[$0] } ?? ""
    }

    /// The server's Custom with its password.
    package func custom(ofServer name: String) -> AgentProxy {
        setting(ofServer: name).fields.proxy(password: password(ofServer: name))
    }

    /// The proxy the server's agents get from Drakkar and where it comes from.
    package func resolved(ofServer name: String) -> ResolvedAgentProxy {
        AgentProxyResolution.server(
            mode: setting(ofServer: name).mode,
            custom: custom(ofServer: name),
            macMode: mac.mode,
            macCustom: macCustom,
            claudeSettings: claudeSettingsProxy
        )
    }

    /// Where the check of `machine` stands; a server that does not answer waits for its connection.
    package func checkState(of machine: ProxyMachine) -> AgentProxyCheckState? {
        if case .server(let name) = machine, machines.reached[name] == nil, checks[machine] != .checking {
            return machines.server(named: name) == nil ? nil : .waitsForConnection
        }
        return checks[machine]
    }

    // MARK: - Changes

    /// Puts This Mac on `mode`.
    package func setMacMode(_ mode: MacProxyMode) {
        guard mac.mode != mode else { return }
        mac.mode = mode
        mac.imported = false
        macChanged()
    }

    /// Makes This Mac's Custom `fields` and `password`: the password goes to Keychain, and a user and password typed
    /// into the address go to their fields.
    package func setMac(fields: AgentProxyFields, password: String) {
        let typed = fields.proxy(password: password).credentialsApart
        let fields = AgentProxyFields(typed)
        guard fields != mac.fields || typed.password != macPassword else { return }
        mac.fields = fields
        mac.imported = false
        if typed.password != macPassword {
            macPassword = typed.password
            macPasswordVersion += 1
            keep(typed.password, for: MacAgentProxy.macAccount)
        }
        macChanged()
    }

    /// Drops the mark that This Mac's fields came from Claude Code's settings, as the page's next opening does.
    package func forgetImport() {
        guard mac.imported else { return }
        mac.imported = false
        save(mac)
    }

    /// Puts the server named `name` on `mode`.
    package func setServerMode(_ name: String, _ mode: ServerProxyMode) {
        guard machines.server(named: name) != nil, setting(ofServer: name).mode != mode else { return }
        machines.update(name) { server in
            var setting = server.proxy ?? ServerProxySetting()
            setting.mode = mode
            server.proxy = setting
        }
        serverChanged(name)
    }

    /// Makes the Custom of the server named `name` `fields` and `password`: the password goes to Keychain, and a user
    /// and password typed into the address go to their fields.
    package func setServer(_ name: String, fields: AgentProxyFields, password: String) {
        guard machines.server(named: name) != nil else { return }
        let typed = fields.proxy(password: password).credentialsApart
        let fields = AgentProxyFields(typed)
        let password = typed.password
        let before = setting(ofServer: name)
        guard fields != before.fields || password != self.password(ofServer: name) else { return }
        let key = before.passwordKey ?? UUID().uuidString
        machines.update(name) { server in
            var setting = server.proxy ?? ServerProxySetting()
            setting.fields = fields
            setting.passwordKey = key
            server.proxy = setting
        }
        passwordKeys[name] = key
        let kept = serverPasswords[key, default: ""]
        // Set even when the same: a read of Keychain under way then leaves it.
        serverPasswords[key] = password
        if kept != password { keep(password, for: MacAgentProxy.serverAccount(key)) }
        serverChanged(name)
    }

    /// Takes This Mac's setting as Drakkar's settings now have it, such as after another window changed them.
    package func settingChanged(_ setting: MacProxySetting?) {
        guard let setting, setting != mac else { return }
        let userChanged = setting.fields.user != mac.fields.user
        mac = setting
        guard userChanged else {
            applyMac(notify: true)
            sendToSame()
            return
        }
        // Another user has another password: what Keychain holds now, unless a newer one comes first.
        macPasswordVersion += 1
        Task { [weak self] in
            guard let self, await loadMacPassword() else { return }
            applyMac(notify: true)
            sendToSame()
        }
    }

    private func macChanged() {
        save(mac)
        // The last check was of another proxy.
        checking.removeValue(forKey: .thisMac)?.cancel()
        checks[.thisMac] = nil
        applyMac(notify: true)
        sendToSame()
    }

    private func serverChanged(_ name: String) {
        checking.removeValue(forKey: .server(name))?.cancel()
        checks[.server(name)] = nil
        send(name, changed: true)
    }

    /// Takes ``macProxy`` as what This Mac's agents start with, telling the app when it changed.
    private func applyMac(notify: Bool) {
        let proxy = macProxy
        guard proxy != appliedMacProxy else { return }
        appliedMacProxy = proxy
        if notify { onMacProxyChange?() }
    }

    /// Sends every server on Same as This Mac what it gets now.
    private func sendToSame() {
        for server in machines.servers where (server.proxy?.mode ?? .same) == .same {
            send(server.name, changed: true)
        }
    }

    private func keep(_ password: String, for account: String) {
        let keychain = services.keychain
        keeping = Task { [previous = keeping] in
            await previous?.value
            do throws(KeychainError) {
                if password.isEmpty {
                    try await keychain.remove(account)
                } else {
                    try await keychain.store(password, for: account)
                }
            } catch {
                Self.log.error("A proxy's password was not kept", error: error)
            }
        }
    }

    // MARK: - Servers

    /// Looks at which servers answer: one that answers anew gets its proxy and is checked, one removed is forgotten.
    package func reachChanged() {
        let kept = Set(machines.servers.map(\.name))
        for (name, key) in passwordKeys where !kept.contains(name) {
            passwordKeys[name] = nil
            serverPasswords[key] = nil
            keep("", for: MacAgentProxy.serverAccount(key))
        }
        for name in delivered.keys where !kept.contains(name) { delivered[name] = nil }
        for machine in checks.keys {
            if case .server(let name) = machine, !kept.contains(name) { checks[machine] = nil }
        }
        // Before the passwords are read nothing goes: once they are, every server that answers then gets its proxy.
        guard isReady else { return }
        let now = Set(machines.reached.keys).intersection(kept)
        for name in reached.subtracting(now) { delivered[name] = nil }
        let anew = now.subtracting(reached)
        reached = now
        for name in anew.sorted() { send(name, changed: false) }
    }

    /// Forgets `server`, which left the list, answering or not: its password leaves Keychain.
    package func removed(_ server: SavedServer) {
        if let key = passwordKeys.removeValue(forKey: server.name) ?? server.proxy?.passwordKey {
            serverPasswords[key] = nil
            keep("", for: MacAgentProxy.serverAccount(key))
        }
        delivered[server.name] = nil
        reached.remove(server.name)
        checking.removeValue(forKey: .server(server.name))?.cancel()
        checks[.server(server.name)] = nil
    }

    /// The server named `old` is named `new` now.
    package func renamed(_ old: String, to new: String) {
        if let key = passwordKeys.removeValue(forKey: old) { passwordKeys[new] = key }
        if let value = delivered.removeValue(forKey: old) { delivered[new] = value }
        if reached.remove(old) != nil { reached.insert(new) }
        if let state = checks.removeValue(forKey: .server(old)) { checks[.server(new)] = state }
    }

    /// Gives the server named `name` its proxy through `client`, after the reading of the passwords and any send under
    /// way to it, and returns once its host took it or refused, which is logged.
    ///
    /// The setup of a server gives it so before installing Claude Code, whose download goes through it, maybe before
    /// the server answers in the list.
    package func give(_ name: String, through client: HostClient) async {
        await loading?.value
        await enqueue(name) { [weak self] in await self?.deliver(name, through: client, changed: false) }.value
    }

    /// Sends the server named `name` its proxy now, after any send under way, then checks it there.
    ///
    /// - Parameters:
    ///   - name: The server.
    ///   - changed: Whether the proxy changed, rather than the server connected.
    private func send(_ name: String, changed: Bool) {
        guard isReady, machines.reached[name] != nil else { return }
        enqueue(name) { [weak self] in await self?.deliver(name, through: nil, changed: changed) }
    }

    /// Runs `work` after the send under way to the server named `name`: the host takes the proxies in the order they
    /// were sent.
    @discardableResult
    private func enqueue(_ name: String, _ work: @escaping () async -> Void) -> Task<Void, Never> {
        let previous = sending[name]
        let task = Task {
            await previous?.value
            await work()
        }
        sending[name] = task
        return task
    }

    /// Sends the server named `name` what it gets now.
    ///
    /// - Parameters:
    ///   - name: The server.
    ///   - given: The client to send through; `nil` takes the server's while its host answers.
    ///   - changed: Whether the proxy changed, rather than the server connected.
    private func deliver(_ name: String, through given: HostClient?, changed: Bool) async {
        guard !Task.isCancelled, let client = given ?? answering(name) else { return }
        let proxy = resolved(ofServer: name).proxy
        do throws(HostError) {
            try await HostClaudeSetup(client: client).setProxy(proxy)
        } catch {
            Self.log.error("A server did not take its proxy: \(error.kind)", detail: name)
            return
        }
        // Re-check after await: the server may have gone, been renamed or connected anew.
        guard answering(name) === client else { return }
        let before = delivered[name]
        delivered[name] = .some(proxy)
        if changed, before != .some(proxy) { onServerProxyChange?(name) }
        check(.server(name))
    }

    /// The client of the server named `name` while its host answers.
    private func answering(_ name: String) -> HostClient? {
        guard machines.reached[name] != nil else { return nil }
        return machines.link(of: name)?.client
    }

    // MARK: - Checks

    /// Checks the proxy of `machine` where its agents run: This Mac's here, a server's from its host.
    package func check(_ machine: ProxyMachine) {
        checking[machine]?.cancel()
        checks[machine] = .checking
        let task: Task<Void, Never>
        switch machine {
        case .thisMac:
            let proxy = macAgentsProxy
            let check = services.check
            task = Task { [weak self] in
                let result = await check(proxy)
                guard !Task.isCancelled else { return }
                self?.checked(machine, result)
            }
        case .server(let name):
            guard let client = answering(name) else {
                checks[machine] = nil
                return
            }
            task = Task { [weak self] in
                do throws(HostError) {
                    let result = try await HostClaudeSetup(client: client).checkProxy()
                    guard !Task.isCancelled else { return }
                    self?.checked(machine, result)
                } catch {
                    guard !Task.isCancelled else { return }
                    // A server that dropped checks once it is back.
                    self?.checks[machine] = nil
                    self?.checking[machine] = nil
                }
            }
        }
        checking[machine] = task
    }

    private func checked(_ machine: ProxyMachine, _ result: AgentProxyCheck) {
        checks[machine] = .checked(result, at: now())
        checking[machine] = nil
    }

    // MARK: - This Mac's Claude Code settings

    private func readClaudeSettingsProxy() async -> AgentProxy? {
        await services.readClaudeSettings().flatMap(ClaudeSettingsProxy.proxy(fromSettings:))
    }

    /// Follows This Mac's Claude Code settings: a proxy there that changed goes to the servers it reaches.
    private func follow() {
        guard watching == nil, let watcher else { return }
        let suffix = "/" + services.claudeSettings.lastPathComponent
        let events = watcher.changes(under: services.claudeFolder, latency: .seconds(1), depth: .levels(1))
        watching = Task { [weak self] in
            for await batch in events {
                guard batch.contains(where: { $0.path.hasSuffix(suffix) || $0.flags.contains(.mustRescan) }) else {
                    continue
                }
                await self?.claudeSettingsChanged()
            }
        }
    }

    private func claudeSettingsChanged() async {
        let proxy = await readClaudeSettingsProxy()
        guard proxy != claudeSettingsProxy else { return }
        claudeSettingsProxy = proxy
        guard mac.mode == .none else { return }
        sendToSame()
    }
}
