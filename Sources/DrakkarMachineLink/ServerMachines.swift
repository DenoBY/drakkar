import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import DrakkarUI
import Foundation
import os

/// What the machine list takes from the app: how it reaches servers and what it shows on this Mac.
package struct ServerKit {
    /// This build: the one the servers' hosts run.
    package var build: String
    /// The name of this Mac on the servers' hosts.
    package var macName = "This Mac"
    /// Makes the ssh of a server, its questions going to the handler.
    package var makeSession: ServerSessionMaker
    /// Makes the first look at a server and the install of this build's host, over its ssh.
    package var makeInstaller: (any RemoteShell) -> any HostInstalling & ServerChecking
    /// The Mac's wakes and network changes, which reconnect at once.
    package var systemEvents: any SystemEventSource
    /// Timings of reconnecting.
    package var connection = RemoteHostClient.Configuration()
    /// The hosts of the user's ssh config, for Connect a server.
    package var sshHosts: () async -> [SSHConfigHosts.Host]
    /// Reads this Mac's public key, the line Add this Mac's key puts on a server.
    package var publicKey: () throws -> String
    /// The public key's file as the card names it.
    package var publicKeyPath = "~/.ssh/id_ed25519.pub"
    /// Asks the user for a key file; `nil` when they cancel.
    package var pickKeyFile: () async -> String?
    /// What a setup takes from this Mac.
    package var mac: () async -> MacSide
    /// Shows a card of the machine screens over the window the user works in.
    package var show: (MachineCard) -> Void
    /// Posts the one notification of what the servers did while this Mac was away.
    package var notify: (AwaySummary) -> Void
    /// How long the summaries of servers that come back together wait for each other.
    package var awayGathering: Duration = .seconds(3)
    /// The origins of this Mac's projects: Settings › Machines lists their hostings under a server's git access.
    package var origins: () async -> [String] = { [] }

    package init(
        build: String,
        makeSession: @escaping ServerSessionMaker,
        makeInstaller: @escaping (any RemoteShell) -> any HostInstalling & ServerChecking,
        systemEvents: any SystemEventSource,
        sshHosts: @escaping () async -> [SSHConfigHosts.Host],
        publicKey: @escaping () throws -> String,
        pickKeyFile: @escaping () async -> String?,
        mac: @escaping () async -> MacSide,
        show: @escaping (MachineCard) -> Void,
        notify: @escaping (AwaySummary) -> Void
    ) {
        self.build = build
        self.makeSession = makeSession
        self.makeInstaller = makeInstaller
        self.systemEvents = systemEvents
        self.sshHosts = sshHosts
        self.publicKey = publicKey
        self.pickKeyFile = pickKeyFile
        self.mac = mac
        self.show = show
        self.notify = notify
    }
}

/// The servers of the machine list as the window shows them: their links kept connected through ``MachineStore``,
/// their statuses on Welcome, Settings › Machines, the labels and the bell, and Connect a server and the setup.
///
/// It is the one reader of each server's `RemoteHostClient.statusChanges`: State cannot name the status, so it
/// tells ``MachineStore`` what the machine keeps of it (its `hostId`, when it was last seen, the notices seen).
package final class ServerMachines {
    package let model: MachinesModel
    package let marks: MachineMarks
    package let bell: MachineBell
    let store: MachineStore
    let kit: ServerKit
    var remotes: [String: RemoteHostClient] = [:]
    var sessions: [String: any ServerSession] = [:]
    private var watches: [String: Task<Void, Never>] = [:]
    /// The subscriptions to each server's notices, by its name: a trouble the host posts or drops while connected
    /// shows at once.
    private var noticeWatches: [String: Task<Void, Never>] = [:]
    var statuses: [String: RemoteHostClient.Status] = [:]
    private var concerns: [String: MachineConcerns] = [:]
    private var facts: [String: MachineDetail] = [:]
    private var away: [Away] = []
    private var gathering: Task<Void, Never>?
    /// When each server was last seen before it answered this time, by name: what it did since is what this Mac
    /// missed.
    private var awaySince: [String: Date] = [:]
    /// Connect a server while its card is up.
    var connecting: ConnectCard?
    /// The setup while its card is up.
    var setup: SetupCard?
    /// Add <project> to <server>, as the setup's last step asks it: the server's name, then the project's.
    package var onAddProject: ((_ server: String, _ project: String) -> Void)?
    /// Logs of a server: opens a tab on it that follows the host's log; false when no window has a place there.
    package var onOpenLogs: ((_ server: String) -> Bool)?
    /// The projects' places open on each server, by its name, as Settings › Machines lists them.
    package var projects: [String: [MachineProject]] = [:] {
        didSet { if projects != oldValue { refresh() } }
    }
    /// What each server's git has, by its name, as last read: its key and the commits' name and email.
    var gits: [String: GitAccessStatus] = [:]
    /// How each server's git reaches each hosting, by the server's name and the hosting, as Check access last found.
    var hostingAccess: [String: [String: GitHosting.Access]] = [:]
    /// The origins of this Mac's projects, whose hostings Settings › Machines lists for git access.
    var origins: [String] = []
    /// Syncs the connections to the servers: Settings › Machines counts what each holds, Retry runs it again.
    package var connectionsSync: ConnectionsSyncRunner? {
        didSet {
            connectionsSync?.onChange = { [weak self] in self?.refresh() }
            refresh()
        }
    }

    /// What a server did while this Mac was away.
    private struct Away {
        var machine: String
        var summary: NoticeSummary
        var since: Date
    }

    /// Connect a server's card: its model and the connector hold each other weakly, this holds both.
    struct ConnectCard {
        var connector: ServerConnector
        var card: ConnectServerModel
        var shown: MachineCard
    }

    /// The setup's card: its model and the setter hold each other weakly, this holds both.
    struct SetupCard {
        var name: String
        var setter: ServerSetter
        var model: MachineSetupModel
        var shown: MachineCard
    }
    static let log = Logger(subsystem: "dev.drakkar", category: "machines")

    /// Creates the machine list over `store`; nothing connects until the store starts.
    ///
    /// The caller gives the store its list with ``link(for:client:)`` as the way to a saved server.
    ///
    /// - Parameters:
    ///   - store: The machines: it keeps the servers and their links.
    ///   - thisMac: This Mac as the list shows it.
    ///   - kit: How it reaches servers and what it shows on this Mac.
    package init(store: MachineStore, thisMac: MachineSummary, kit: ServerKit) {
        self.store = store
        self.kit = kit
        model = MachinesModel(thisMac: thisMac)
        marks = MachineMarks(machines: model)
        bell = MachineBell(machines: model)
        model.perform = { [weak self] action in self?.perform(action) }
        Task { [weak self, store] in
            await store.serversLoaded()
            self?.refresh()
            await self?.takeConfigPorts()
        }
    }

    /// Takes the port ssh resolves now for each server of the user's ssh config: the config owns it, and it may have
    /// changed since the server was added.
    private func takeConfigPorts() async {
        guard store.servers.contains(where: { $0.configHost != nil }) else { return }
        let hosts = await kit.sshHosts()
        // The list as it is after the await: servers may have come or gone.
        for server in store.servers {
            guard let name = server.configHost, let host = hosts.first(where: { $0.name == name }),
                host.port != server.port
            else { continue }
            store.update(server.name) { $0.port = host.port }
        }
        refresh()
    }

    // MARK: - Links

    /// The link of a saved server as the app starts: its ssh asks nothing, since no card is up to answer; a server
    /// that needs a password, a code or a host key stays out of reach, and Reconnect only tries again without asking.
    ///
    /// - Parameters:
    ///   - saved: The server.
    ///   - client: The id this Mac goes by on its host.
    /// - Returns: Its link, followed from now on; one that never connects when its address makes no ssh target.
    package func link(for saved: SavedServer, client: String) -> any ServerLink {
        let target = ConnectTarget(
            name: saved.name,
            address: saved.address,
            port: saved.port,
            configHost: saved.configHost
        )
        let session: any ServerSession
        do throws(SSHTargetError) {
            session = try kit.makeSession(target, saved.keyFile) { _ in .cancel }
        } catch {
            Self.log.error("A saved server makes no ssh target: \(String(describing: error), privacy: .private)")
            return UnreachableServer(name: saved.name)
        }
        return remote(for: saved, session: session, link: UnattendedLink(session: session), client: client)
    }

    /// The client of a server over `session`, followed from now on.
    ///
    /// - Parameters:
    ///   - saved: The server.
    ///   - session: Its ssh.
    ///   - link: How its client connects; `session` itself when that is `nil`.
    ///   - client: The id this Mac goes by on its host.
    /// - Returns: The client.
    func remote(
        for saved: SavedServer,
        session: any ServerSession,
        link: (any RemoteLink)? = nil,
        client: String
    ) -> RemoteHostClient {
        let identity = HostClient.Identity(
            build: kit.build,
            client: ClientInfo(kind: .mac, id: client, name: kit.macName),
            requiresExactBuild: true
        )
        let remote = RemoteHostClient(
            client: HostClient(identity: identity),
            expectedHost: saved.hostId.map(HostID.init(rawValue:)),
            link: link ?? session,
            installer: kit.makeInstaller(session),
            systemEvents: kit.systemEvents,
            configuration: kit.connection
        )
        remotes[saved.name] = remote
        sessions[saved.name] = session
        follow(saved.name, remote)
        return remote
    }

    private func follow(_ name: String, _ remote: RemoteHostClient) {
        watches[name]?.cancel()
        let changes = remote.statusChanges
        watches[name] = Task { [weak self] in
            for await status in changes {
                await self?.changed(name, to: status, remote: remote)
            }
        }
        followNotices(name, remote)
    }

    /// Follows the host's `notices` while the server is kept: each change reads its troubles again.
    ///
    /// The client subscribes again after each reconnect, and after a failure or a lag, by itself; only a host without
    /// events tells its troubles on each connect alone.
    private func followNotices(_ name: String, _ remote: RemoteHostClient) {
        noticeWatches[name]?.cancel()
        let deliveries = remote.client.follow([.notices], afterLag: .fromSnapshots)
        noticeWatches[name] = Task { [weak self] in
            for await _ in deliveries {
                await self?.noticesChanged(name, remote: remote)
            }
        }
    }

    /// Reads the troubles of the server's notices again after they changed while it was connected.
    private func noticesChanged(_ name: String, remote: RemoteHostClient) async {
        guard remotes[name] === remote, statuses[name].map(Self.isOnline) ?? false else { return }
        let standing = try? await HostNoticeList(client: remote.client).standing(after: nil)
        // Re-check after await: the server may have been removed or gone meanwhile.
        guard let standing, remotes[name] === remote, store.server(named: name) != nil else { return }
        var concern = concerns[name] ?? MachineConcerns()
        concern.troubles = MachineConcerns.troubles(of: standing.notices)
        guard concern != concerns[name] else { return }
        concerns[name] = concern
        refresh()
    }

    /// Forgets the server named `name`: its link stops, nothing on the server is touched.
    func forget(_ name: String) async {
        if setup?.name == name { closeSetup(startingLink: false) }
        watches.removeValue(forKey: name)?.cancel()
        noticeWatches.removeValue(forKey: name)?.cancel()
        awaySince[name] = nil
        remotes[name] = nil
        sessions[name] = nil
        statuses[name] = nil
        concerns[name] = nil
        facts[name] = nil
        gits[name] = nil
        hostingAccess[name] = nil
        await store.remove(name)
        refresh()
    }

    /// A link that never connects, for a server whose list is gone.
    package static func noLink(named name: String) -> any ServerLink {
        UnreachableServer(name: name)
    }

    // MARK: - Statuses

    private func changed(_ name: String, to status: RemoteHostClient.Status, remote: RemoteHostClient) async {
        // Re-check after await: the server may have been removed.
        guard remotes[name] === remote else { return }
        let before = statuses[name]
        statuses[name] = status
        if case .online(let result) = status {
            await cameOnline(name, result, remote: remote, wasOnline: before.map(Self.isOnline) ?? false)
            // Re-check after await: the server may have been removed, or gone again.
            if remotes[name] === remote, statuses[name].map(Self.isOnline) ?? false, let home = result.home {
                store.noteReached(
                    name,
                    ServerReach(
                        hostId: result.hostId,
                        home: URL(filePath: home, directoryHint: .isDirectory),
                        shell: result.shell
                    )
                )
            }
        } else {
            store.noteUnreached(name)
            if let before, Self.isOnline(before) { store.update(name) { $0.lastSeen = Date() } }
        }
        refresh()
    }

    static func isOnline(_ status: RemoteHostClient.Status) -> Bool {
        if case .online = status { return true }
        return false
    }

    /// What the host tells once it answers: its id the first time, its Claude sign-in and its troubles.
    private func cameOnline(_ name: String, _ result: InitializeResult, remote: RemoteHostClient, wasOnline: Bool)
        async
    {
        guard !wasOnline, let saved = store.server(named: name) else { return }
        if let lastSeen = saved.lastSeen { awaySince[name] = lastSeen }
        store.update(name) { server in
            if server.hostId == nil { server.hostId = result.hostId.rawValue }
            server.lastSeen = Date()
        }
        var detail = facts[name] ?? MachineDetail()
        detail.architecture = result.arch
        detail.hostVersion = result.build
        facts[name] = detail
        let claude = try? await HostClaudeSetup(client: remote.client).authStatus()
        let standing = try? await HostNoticeList(client: remote.client).standing(after: nil)
        // Re-check after await: the server may have been removed or gone again.
        guard remotes[name] === remote, store.server(named: name) != nil else { return }
        concerns[name] = MachineConcerns(
            troubles: MachineConcerns.troubles(of: standing?.notices ?? []),
            claude: claude
        )
        lookAtGit(name)
    }

    /// Takes what the server with the host id `host` posted while this Mac was not connected: the servers that come
    /// back together make one row of the bell and one notification.
    package func cameBack(host: HostID, _ summary: NoticeSummary) {
        guard summary.events > 0, let server = store.servers.first(where: { $0.hostId == host.rawValue }) else {
            return
        }
        cameBack(server.name, summary, since: awaySince[server.name] ?? server.lastSeen ?? Date())
    }

    /// Gathers the summaries of the servers that come back together into one row of the bell and one notification.
    private func cameBack(_ name: String, _ summary: NoticeSummary, since: Date) {
        away.removeAll { $0.machine == name }
        away.append(Away(machine: name, summary: summary, since: since))
        guard gathering == nil else { return }
        gathering = Task { [weak self, delay = kit.awayGathering] in
            try? await Task.sleep(for: delay)
            self?.tellAway()
        }
    }

    private func tellAway() {
        gathering = nil
        let summaries = away
        away = []
        let since = summaries.map(\.since).min() ?? Date()
        guard let summary = AwaySummary(summaries.map { ($0.machine, $0.summary) }, since: since) else { return }
        bell.cameBack(summary)
        kit.notify(summary)
    }

    /// Takes the server's Claude sign-in as its host read it.
    func updateClaude(_ name: String, _ claude: ClaudeAuthStatus?) {
        var known = concerns[name] ?? MachineConcerns()
        known.claude = claude
        concerns[name] = known
        refresh()
    }

    /// Puts the servers of the store on the screens, each with its health.
    func refresh() {
        let saved = store.servers
        model.servers = saved.map { server in
            MachineSummary(name: server.name, address: server.address, health: health(of: server))
        }
        var details = model.details.filter { $0.key == model.thisMac.name }
        for server in saved {
            var detail = facts[server.name] ?? MachineDetail()
            detail.port = server.port
            detail.fromSSHConfig = server.configHost != nil
            detail.lastError = statuses[server.name].flatMap(MachineState.lastError(of:))
            detail.sync = SyncFacts(
                connections: server.syncConnections,
                synced: syncedCount(of: server),
                instructions: server.syncInstructions
            )
            if let method = server.signInMethod.flatMap(ClaudeSignInMethod.init(rawValue:)) {
                detail.signIn = SignInFacts(method: method, account: concerns[server.name]?.claude?.email)
            }
            fillGit(of: server, into: &detail)
            detail.projects = projects[server.name] ?? []
            details[server.name] = detail
        }
        model.details = details
        for case (.workspace(let path), let machine) in marks.places {
            guard let server = saved.first(where: { $0.name == machine }) else { continue }
            marks.links[path] = MachineState.link(
                of: statuses[server.name] ?? .stopped,
                concerns: concerns(of: server),
                lastSeen: server.lastSeen
            )
        }
    }

    /// How many connections the server holds as of its last sync this run; `nil` before one, or with its sync off.
    private func syncedCount(of server: SavedServer) -> Int? {
        guard server.syncConnections, case .synced(let count) = connectionsSync?.outcomes[server.name] else {
            return nil
        }
        return count
    }

    private func health(of server: SavedServer) -> MachineHealth {
        MachineState.health(
            of: statuses[server.name] ?? .stopped,
            concerns: concerns(of: server),
            lastSeen: server.lastSeen
        )
    }

    private func concerns(of server: SavedServer) -> MachineConcerns {
        var concerns = concerns[server.name] ?? MachineConcerns()
        concerns.tokenSince = server.tokenSince
        concerns.setupFinished = server.setupFinished
        return concerns
    }

    // MARK: - What the user asks

    func perform(_ action: MachineAction) {
        switch action {
        case .connectServer:
            connectServer()
        case .reconnect(let name):
            guard let link = store.link(of: name) else { return }
            Task { await link.reconnectNow() }
        case .continueSetup(let name), .signIn(let name):
            continueSetup(name)
        case .setSyncConnections(let name, let on):
            store.update(name) { $0.syncConnections = on }
            refresh()
        case .setSyncInstructions(let name, let on):
            store.update(name) { $0.syncInstructions = on }
            refresh()
        case .remove, .restartHost, .logs, .showKey, .changeCommitIdentity, .checkGitAccess, .addProject, .fixSandbox,
            .retrySync:
            performInPanel(action)
        }
    }
}

/// The ssh of a saved server as its client connects over it: no card is up to answer ssh, so every connect is one
/// that may not ask, and one that would have to ends with `signInNeeded` rather than a question no one dismissed.
struct UnattendedLink: RemoteLink {
    let session: any ServerSession

    func open(interactive: Bool) async throws(SSHFailure) -> any HostTransport {
        try await session.open(interactive: false)
    }

    func ended(_ transport: any HostTransport) async -> SSHFailure? {
        await session.ended(transport)
    }

    func isHealthy() async -> Bool {
        await session.isHealthy()
    }

    func close() async {
        await session.close()
    }
}

/// The link of a saved server ssh cannot reach as written: it never connects.
struct UnreachableServer: ServerLink {
    let client: HostClient

    init(name: String) {
        client = HostClient(
            identity: HostClient.Identity(
                build: "",
                client: ClientInfo(kind: .mac, id: name, name: name),
                requiresExactBuild: true
            )
        )
    }

    func start() async {}
    func reconnectNow() async {}
    func stop() async {}
}

extension RemoteHostClient: ServerLink {}
