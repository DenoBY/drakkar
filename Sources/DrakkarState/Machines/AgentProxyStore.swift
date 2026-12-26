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
    package var settings: [AgentKind: AgentProxySettings]
    /// Asks the hosts `agents` talk to from This Mac through a proxy, `nil` for none; tells of the first agent's when
    /// all answer.
    package var check: @Sendable (AgentProxy?, _ agents: [AgentKind]) async -> AgentProxyCheck
    /// The environment This Mac's agents start in, as the panes inherit it: on None its proxy is theirs unless their
    /// own settings have one.
    package var environment: [String: String]

    package init(
        keychain: any KeychainStore,
        settings: [AgentKind: AgentProxySettings],
        check: @escaping @Sendable (AgentProxy?, _ agents: [AgentKind]) async -> AgentProxyCheck,
        environment: [String: String] = [:]
    ) {
        self.keychain = keychain
        self.settings = settings
        self.check = check
        self.environment = environment
    }
}

/// What the app does for the proxy of This Mac's agents.
@MainActor
package protocol AgentProxyStoreDelegate: AnyObject {
    var agentsBehindMacProxy: [AgentKind] { get }
    /// Saves This Mac's setting in Drakkar's settings.
    func saveMacProxy(_ setting: MacProxySetting)
    /// Takes a change of what This Mac's agents start with, ``AgentProxyStore/macProxy`` already the new one, or on
    /// None the exceptions of its agents' own settings: the app writes the agent files again.
    func macProxyChanged()
}

/// What the machine list does once a server took its proxy.
@MainActor
package protocol ServerProxyDelegate: AnyObject {
    /// Takes the name of a server whose host took the proxy after a change of it, the user's or of This Mac's agents'
    /// own settings, when it is not the one the host took before: an install of the agent that failed for the proxy
    /// goes again.
    func proxyChanged(of server: String)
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
    /// It ended at `at`, with what each agent of the machine got from its own host.
    case checked([AgentProxyCheck], at: Date)
    /// The server does not answer: Drakkar checks once it does.
    case waitsForConnection
    /// The server's host refused the proxy, for `reason`: its agents start with the one before until it takes it,
    /// which it is sent again on its next connect, or by Check.
    case notApplied(reason: String)
}

/// The proxy every machine's agents start with: This Mac's in Drakkar's settings, each server's in the machine list,
/// the passwords in Keychain; what each server gets, sent to its host; and the checks.
///
/// This Mac's proxy (``macProxy``) goes to the agents' adapters, which give it to their agents, and
/// ``delegate`` has the app write their files again. A server gets its proxy (``resolved(ofServer:)``) once the
/// passwords are read, when it connects and whenever that changes, This Mac's agents' own settings included, which
/// the store follows; one send to a server at a time, its checks in the same queue. Its host keeps it, and Drakkar
/// checks it from there; one that refused it is not applied until it takes one. Agents at work keep the proxy they
/// started with.
@MainActor
@Observable
package final class AgentProxyStore {
    /// This Mac's setting.
    package private(set) var mac = MacProxySetting()
    /// The password of This Mac's Custom.
    package private(set) var macPassword = ""
    /// The HTTP or HTTPS proxy of This Mac's agents' own settings, `nil` without one.
    package private(set) var agentSettingsProxy: AgentOwnProxy?
    /// The last check of each machine, as it stands.
    package private(set) var checks: [ProxyMachine: AgentProxyCheckState] = [:]
    /// The servers whose host refused the last proxy sent, by name.
    private var undelivered: [String: Undelivered] = [:]
    /// The passwords of the servers' Custom, by their setting's ``ServerProxySetting/passwordKey``.
    private var serverPasswords: [String: String] = [:]

    /// Saves This Mac's setting and writes the agent files again when This Mac's proxy changed.
    @ObservationIgnored package weak var delegate: (any AgentProxyStoreDelegate)?
    /// Told when a server's host took a changed proxy.
    @ObservationIgnored package weak var serverDelegate: (any ServerProxyDelegate)?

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
    @ObservationIgnored private var watching: [Task<Void, Never>] = []
    @ObservationIgnored private var isStarted = false
    /// Whether the servers' passwords are read: only then a server gets its proxy, which would go without them.
    @ObservationIgnored private var isReady = false
    /// The reading of the servers' passwords after the start.
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Counts the changes of This Mac's password: a read from Keychain that a newer one overtook is dropped.
    @ObservationIgnored private var macPasswordVersion = 0
    /// What This Mac's agents started with when the app was last told.
    @ObservationIgnored private var appliedMac: AppliedMac?
    /// `NO_PROXY` and `no_proxy` of This Mac's agents' own settings, which its agents' files keep on None.
    @ObservationIgnored private var agentSettingsNoProxy: [String: String] = [:]
    /// The last change of Keychain: they go one at a time, in the order they were made.
    @ObservationIgnored private var keeping: Task<Void, Never>?

    private static let log = DrakkarLog(.machines)

    /// A proxy a server's host refused.
    private struct Undelivered {
        /// Its words.
        var reason: String
        /// Whether it was a change, rather than a connect: once taken, an install that failed for the proxy goes again.
        var changed: Bool
    }

    /// What This Mac's agents start with from Drakkar: its proxy, or on None the exceptions of the agents' own settings
    /// their files keep.
    private struct AppliedMac: Equatable {
        var proxy: AgentProxy?
        var noProxy: [String: String]
    }

    /// How a read of This Mac's password from Keychain went.
    private enum PasswordRead {
        case taken
        /// A password typed or a setting taken meanwhile is newer.
        case overtaken
        /// Keychain would ask the user.
        case needsDialog
    }

    /// - Parameters:
    ///   - machines: The servers, their settings and their clients.
    ///   - services: Keychain, This Mac's agents' own settings, its check and the variables of its launchers.
    ///   - watcher: Follows This Mac's agents' own settings; `nil` reads its settings only at the start.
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

    /// Takes This Mac's setting from Drakkar's settings, on the first start the proxy of its agents' own settings, and
    /// reads its password; then follows its agents' own settings, reads the servers' passwords once the servers are
    /// loaded, and sends each server that answers its proxy.
    ///
    /// This Mac's password is read without a dialog: the start goes on, the agents' files are written without it, and
    /// a password Keychain asks the user for comes after, the files written again then. No server gets its proxy
    /// before the passwords are read.
    ///
    /// - Parameter setting: This Mac's setting in Drakkar's settings; `nil` before the first start of the feature.
    package func start(_ setting: MacProxySetting?) async {
        guard !isStarted else { return }
        isStarted = true
        await takeAgentSettings()
        var asksForMacPassword = false
        if let setting {
            mac = setting
            // Read on None too: a switch to Custom takes it at once.
            if !setting.fields.user.isEmpty {
                asksForMacPassword = await loadMacPassword(dialogs: false) == .needsDialog
            }
        } else {
            await importAgentSettingsProxy()
        }
        applyMac(notify: false)
        follow()
        loading = Task { [weak self] in
            if asksForMacPassword, await self?.loadMacPassword(dialogs: true) == .taken { self?.applyMac(notify: true) }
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
        for task in watching { task.cancel() }
        watching = []
        for task in Array(sending.values) + Array(checking.values) { task.cancel() }
        sending = [:]
        checking = [:]
    }

    /// The setting on the first start: Custom with the proxy of This Mac's agents' own settings, marked imported, else
    /// None; once for the life of Drakkar's settings.
    private func importAgentSettingsProxy() async {
        guard let found = agentSettingsProxy?.proxy else {
            mac = MacProxySetting()
            delegate?.saveMacProxy(mac)
            return
        }
        mac = MacProxySetting(mode: .custom, fields: AgentProxyFields(found), imported: true)
        macPassword = found.password
        macPasswordVersion += 1
        delegate?.saveMacProxy(mac)
        if !found.password.isEmpty { keep(found.password, for: MacAgentProxy.macAccount) }
    }

    /// Reads This Mac's password from Keychain.
    ///
    /// - Parameter dialogs: Whether Keychain may ask the user; without, a read that would ask leaves the password.
    /// - Returns: How the read went.
    private func loadMacPassword(dialogs: Bool) async -> PasswordRead {
        let version = macPasswordVersion
        let keychain = dialogs ? services.keychain : services.keychain.refusingDialogs()
        let password: String
        do throws(KeychainError) {
            password = try await keychain.value(of: MacAgentProxy.macAccount) ?? ""
        } catch {
            if !dialogs, error != .notText { return .needsDialog }
            Self.log.error("A proxy's password was not read", error: error, context: MacAgentProxy.macAccount)
            password = ""
        }
        // Re-check after await: a newer password wins over the one read.
        guard version == macPasswordVersion else { return .overtaken }
        macPassword = password
        return .taken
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

    /// What This Mac's agents use: Drakkar's, else on None the one of its agents' own settings, else the one of the
    /// environment they start in; what This Mac's check goes through.
    package var macAgentsProxy: AgentProxy? {
        guard mac.mode == .none else { return macProxy }
        return agentSettingsProxy?.proxy ?? AgentProxy.inEnvironment(services.environment)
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
            agentSettings: agentSettingsProxy
        )
    }

    /// Where the check of `machine` stands: a server whose host refused its proxy says so until it takes one, and
    /// one that does not answer waits for its connection.
    package func checkState(of machine: ProxyMachine) -> AgentProxyCheckState? {
        guard case .server(let name) = machine, checks[machine] != .checking else { return checks[machine] }
        if let failure = undelivered[name] { return .notApplied(reason: failure.reason) }
        if machines.reached[name] == nil { return machines.server(named: name) == nil ? nil : .waitsForConnection }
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

    /// Drops the mark that This Mac's fields came from an agent's own settings, as the page's next opening does.
    package func forgetImport() {
        guard mac.imported else { return }
        mac.imported = false
        delegate?.saveMacProxy(mac)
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
        forgetMacCheck()
        guard userChanged else {
            applyMac(notify: true)
            sendToSame()
            return
        }
        // Another user has another password: what Keychain holds now, unless a newer one comes first.
        macPasswordVersion += 1
        Task { [weak self] in
            guard let self, await loadMacPassword(dialogs: true) == .taken else { return }
            applyMac(notify: true)
            sendToSame()
        }
    }

    private func macChanged() {
        delegate?.saveMacProxy(mac)
        forgetMacCheck()
        applyMac(notify: true)
        sendToSame()
    }

    /// Drops This Mac's last check: it was of another proxy.
    private func forgetMacCheck() {
        checking.removeValue(forKey: .thisMac)?.cancel()
        checks[.thisMac] = nil
    }

    private func serverChanged(_ name: String) {
        checking.removeValue(forKey: .server(name))?.cancel()
        checks[.server(name)] = nil
        send(name, changed: true)
    }

    /// Takes ``macProxy`` as what This Mac's agents start with, telling the app when it changed; on None, the
    /// exceptions of its agents' own settings, which their files keep, too.
    private func applyMac(notify: Bool) {
        let proxy = macProxy
        let applied = AppliedMac(proxy: proxy, noProxy: proxy == nil ? agentSettingsNoProxy : [:])
        guard applied != appliedMac else { return }
        appliedMac = applied
        if notify { delegate?.macProxyChanged() }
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
        for name in undelivered.keys where !kept.contains(name) { undelivered[name] = nil }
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
        undelivered[server.name] = nil
        reached.remove(server.name)
        checking.removeValue(forKey: .server(server.name))?.cancel()
        checks[.server(server.name)] = nil
    }

    /// The server named `old` is named `new` now: the sends and checks under way go on under the new name.
    package func renamed(_ old: String, to new: String) {
        if let key = passwordKeys.removeValue(forKey: old) { passwordKeys[new] = key }
        if let value = delivered.removeValue(forKey: old) { delivered[new] = value }
        if let value = undelivered.removeValue(forKey: old) { undelivered[new] = value }
        if let task = sending.removeValue(forKey: old) { sending[new] = task }
        if reached.remove(old) != nil { reached.insert(new) }
        if let state = checks.removeValue(forKey: .server(old)) { checks[.server(new)] = state }
        if let task = checking.removeValue(forKey: .server(old)) { checking[.server(new)] = task }
    }

    /// Gives the server named `name` its proxy through `client`, after the reading of the passwords and any send under
    /// way to it, and returns once its host took it or refused, which is logged.
    ///
    /// The setup of a server gives it so before installing the agent, whose download goes through it, maybe before
    /// the server answers in the list.
    package func give(_ name: String, through client: HostClient) async {
        await loading?.value
        // Re-check after await: the server may have been renamed meanwhile.
        let name = serverName(of: client) ?? name
        await enqueue(name) { [weak self] in _ = await self?.deliver(name, through: client, changed: false) }.value
    }

    /// Sends the server named `name` its proxy now, after any send under way, then checks it there.
    ///
    /// - Parameters:
    ///   - name: The server.
    ///   - changed: Whether the proxy changed, rather than the server connected.
    private func send(_ name: String, changed: Bool) {
        guard isReady, let client = answering(name) else { return }
        enqueue(name) { [weak self] in _ = await self?.deliver(name, through: client, changed: changed) }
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

    /// Sends the server what it gets now through `client`, then checks it there while its host answers.
    ///
    /// A host that refuses it leaves the server ``AgentProxyCheckState/notApplied(reason:)`` until one is taken.
    ///
    /// - Parameters:
    ///   - name: The server's name when the send was asked; the client's server goes by its name now.
    ///   - client: The client of the server's host.
    ///   - changed: Whether the proxy changed, rather than the server connected.
    /// - Returns: Whether the host took it and the check started.
    private func deliver(_ name: String, through client: HostClient, changed: Bool) async -> Bool {
        guard !Task.isCancelled else { return false }
        let name = serverName(of: client) ?? name
        let proxy = resolved(ofServer: name).proxy
        let changed = changed || undelivered[name]?.changed == true
        let refusal: HostError?
        do throws(HostError) {
            // One proxy for every agent of the server: its host keeps it once, whichever agent the call names.
            try await HostAgentSetupClient(client: client, kind: .impliedAgent).setProxy(proxy)
            refusal = nil
        } catch {
            refusal = error
        }
        // Re-check after await: the server may have gone, been renamed or connected anew.
        let now = serverName(of: client) ?? name
        guard machines.server(named: now) != nil else { return false }
        if let refusal {
            Self.log.error("A server did not take its proxy: \(refusal.kind)", detail: now)
            guard refusal != .cancelled else { return false }
            undelivered[now] = Undelivered(reason: ErrorText.of(refusal), changed: changed)
            checks[.server(now)] = nil
            checking[.server(now)] = nil
            return false
        }
        undelivered[now] = nil
        guard answering(now) === client else { return false }
        let before = delivered[now]
        delivered[now] = .some(proxy)
        if changed, before != .some(proxy) { serverDelegate?.proxyChanged(of: now) }
        runCheck(.server(now))
        return true
    }

    /// The client of the server named `name` while its host answers.
    private func answering(_ name: String) -> HostClient? {
        guard machines.reached[name] != nil else { return nil }
        return machines.link(of: name)?.client
    }

    /// The name the server of `client` goes by now; `nil` when it is not in the list.
    private func serverName(of client: HostClient) -> String? {
        machines.servers.first { machines.link(of: $0.name)?.client === client }?.name
    }

    // MARK: - Checks

    /// Checks the proxy of `machine` where its agents run: This Mac's here, a server's from its host.
    ///
    /// A server's check goes in its queue after the sends asked before it, and sends the proxy first when its host
    /// does not hold what it gets now: a check right after a change is of the new proxy.
    package func check(_ machine: ProxyMachine) {
        guard case .server(let name) = machine else {
            runCheck(machine)
            return
        }
        checking[machine]?.cancel()
        guard let client = answering(name) else {
            checks[machine] = nil
            checking[machine] = nil
            return
        }
        checks[machine] = .checking
        checking[machine] = enqueue(name) { [weak self] in await self?.checkInQueue(name, through: client) }
    }

    /// The check of a server in its queue: the proxy sent first unless its host holds it, then the check.
    private func checkInQueue(_ name: String, through client: HostClient) async {
        await loading?.value
        guard !Task.isCancelled, isReady, let name = serverName(of: client) else { return }
        let held = undelivered[name] == nil && delivered[name] == .some(resolved(ofServer: name).proxy)
        if held {
            runCheck(.server(name))
            return
        }
        // Re-check after await: a newer check or change took over meanwhile and leaves its own state.
        guard !(await deliver(name, through: client, changed: false)), !Task.isCancelled,
            let now = serverName(of: client), checks[.server(now)] == .checking
        else { return }
        checks[.server(now)] = nil
        checking[.server(now)] = nil
    }

    /// Runs the check of `machine` now.
    private func runCheck(_ machine: ProxyMachine) {
        checking[machine]?.cancel()
        checks[machine] = .checking
        let task: Task<Void, Never>
        switch machine {
        case .thisMac:
            let proxy = macAgentsProxy
            let check = services.check
            let agents = delegate?.agentsBehindMacProxy ?? []
            task = Task { [weak self] in
                let result = await check(proxy, agents)
                guard !Task.isCancelled else { return }
                self?.checked(machine, [result])
            }
        case .server(let name):
            guard let client = answering(name) else {
                checks[machine] = nil
                checking[machine] = nil
                return
            }
            let agents = machines.server(named: name)?.agents ?? []
            task = Task { [weak self] in
                let results = await Self.checks(of: agents, through: client)
                // Re-check after await: the server may have been renamed or removed meanwhile.
                guard !Task.isCancelled, let self, let name = serverName(of: client) else { return }
                guard let results else {
                    // A server that dropped checks once it is back.
                    checks[.server(name)] = nil
                    checking[.server(name)] = nil
                    return
                }
                checked(.server(name), results)
            }
        }
        checking[machine] = task
    }

    /// What the hosts of `agents` answer the server of `client`; `nil` when it dropped meanwhile.
    private static func checks(of agents: [AgentKind], through client: HostClient) async -> [AgentProxyCheck]? {
        var results: [AgentProxyCheck] = []
        for agent in agents {
            do throws(HostError) {
                results.append(try await HostAgentSetupClient(client: client, kind: agent).checkProxy())
            } catch {
                return nil
            }
        }
        return results
    }

    private func checked(_ machine: ProxyMachine, _ results: [AgentProxyCheck]) {
        checks[machine] = .checked(results, at: now())
        checking[machine] = nil
    }

    // MARK: - This Mac's agents' own settings

    /// Reads This Mac's agents' own settings: their proxy, and their exceptions.
    ///
    /// - Returns: Whether either changed.
    @discardableResult
    private func takeAgentSettings() async -> Bool {
        var proxy: AgentOwnProxy?
        var noProxy: [String: String] = [:]
        for agent in AgentKind.agents {
            guard let found = await services.settings[agent]?.read() else { continue }
            proxy = proxy ?? found.proxy.map { AgentOwnProxy(agent: agent, proxy: $0) }
            noProxy.merge(found.exceptions) { first, _ in first }
        }
        guard proxy != agentSettingsProxy || noProxy != agentSettingsNoProxy else { return false }
        agentSettingsProxy = proxy
        agentSettingsNoProxy = noProxy
        return true
    }

    /// Follows This Mac's agents' own settings: a proxy there that changed goes to the servers it reaches.
    private func follow() {
        guard watching.isEmpty, let watcher else { return }
        // One reader: of two reads at once, the earlier could end last and put its proxy over the newer one.
        let (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let reader = Task { [weak self] in
            for await _ in changes { await self?.agentSettingsChanged() }
        }
        let watchers = services.settings.values.map { settings in
            let suffix = "/" + settings.file.lastPathComponent
            let folder = settings.file.deletingLastPathComponent()
            let events = watcher.changes(under: folder, latency: .seconds(1), depth: .levels(1))
            return Task {
                for await batch in events {
                    guard batch.contains(where: { $0.path.hasSuffix(suffix) || $0.flags.contains(.mustRescan) }) else {
                        continue
                    }
                    changed.yield()
                }
            }
        }
        watching = watchers + [reader]
    }

    private func agentSettingsChanged() async {
        guard await takeAgentSettings(), mac.mode == .none else { return }
        // This Mac's agents went by them: its check was of the way before, and their files keep the exceptions.
        forgetMacCheck()
        applyMac(notify: true)
        sendToSame()
    }
}
