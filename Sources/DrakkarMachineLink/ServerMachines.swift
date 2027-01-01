import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import Foundation

/// What the windows show for the machine screens.
@MainActor
package protocol MachineWindows: AnyObject {
    /// Open in a tab of the setup's setup-token: a shell tab on this Mac with `command` typed at its prompt.
    func openInTab(_ command: String)
    /// Another project or folder… of the setup's First project: Welcome comes forward, whose projects' menus add them.
    func showWelcome()
    /// Cancel setup of a server Drakkar put something on: Settings comes forward on Machines, where Remove machine
    /// asks.
    func showMachines()
}

/// What the machine list takes from the app: how it reaches servers and what it shows on this Mac.
package struct ServerKit {
    /// This build: the one the servers' hosts run.
    package var build: String
    /// The name of this Mac on the servers' hosts.
    package var macName: String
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
    package var show: (MachineCardForm) -> any MachineCardShown
    /// Posts the one notice of what the servers did while this Mac was away.
    package var notify: (AwaySummary) -> Void
    /// Posts news of a server's link: lost, back online, its host's update failed.
    package let tell: (MachineNotice) -> Void
    /// Tells a row of the bell that began in the stack; the notice's id comes back, to take it back once the row goes.
    package let tellBellRow: (MachineBell.Row) -> UUID?
    /// Takes back the notice of a row of the bell that went.
    package let withdrawBellRow: (UUID) -> Void
    package let checkForUpdates: () -> Void
    /// How long the summaries of servers that come back together wait for each other.
    package var awayGathering: Duration = .seconds(3)
    /// Shows each update of a server's host while it runs.
    package private(set) weak var activities: ActivityCenter?
    /// The agents of this Mac that run on servers, with their versions, which Settings › Machines compares a server's
    /// with.
    package let macAgentVersions: () async -> [AgentKind: AgentVersion]
    /// The origins of the projects with a place on the server of the host id, whose access its git is checked for.
    package let placedOrigins: (HostID) async -> [String]
    /// This Mac's time zone, which servers' schedules read their times of day in.
    package let timeZone: () -> TimeZone
    /// The waits before what a server that came online did not tell is read again.
    package var rereads = Backoff(first: .seconds(2), longest: .seconds(30))

    package init(
        build: String,
        macName: String,
        makeSession: @escaping ServerSessionMaker,
        makeInstaller: @escaping (any RemoteShell) -> any HostInstalling & ServerChecking,
        systemEvents: any SystemEventSource,
        sshHosts: @escaping () async -> [SSHConfigHosts.Host],
        publicKey: @escaping () throws -> String,
        pickKeyFile: @escaping () async -> String?,
        mac: @escaping () async -> MacSide,
        show: @escaping (MachineCardForm) -> any MachineCardShown,
        notify: @escaping (AwaySummary) -> Void,
        tell: @escaping (MachineNotice) -> Void,
        tellBellRow: @escaping (MachineBell.Row) -> UUID?,
        withdrawBellRow: @escaping (UUID) -> Void,
        checkForUpdates: @escaping () -> Void,
        activities: ActivityCenter?,
        macAgentVersions: @escaping () async -> [AgentKind: AgentVersion],
        placedOrigins: @escaping (HostID) async -> [String],
        timeZone: @escaping () -> TimeZone = { .autoupdatingCurrent }
    ) {
        self.build = build
        self.macName = macName
        self.makeSession = makeSession
        self.makeInstaller = makeInstaller
        self.systemEvents = systemEvents
        self.sshHosts = sshHosts
        self.publicKey = publicKey
        self.pickKeyFile = pickKeyFile
        self.mac = mac
        self.show = show
        self.notify = notify
        self.tell = tell
        self.tellBellRow = tellBellRow
        self.withdrawBellRow = withdrawBellRow
        self.checkForUpdates = checkForUpdates
        self.activities = activities
        self.macAgentVersions = macAgentVersions
        self.placedOrigins = placedOrigins
        self.timeZone = timeZone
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
    /// The name each saved server's ssh asks its questions under, by name: it follows a rename.
    private var promptRoutes: [String: PromptRoute] = [:]
    private let follower = LinkFollower()
    let linkNews: LinkNews
    private let troubleNotices = TroubleNotices()
    var statuses: [String: RemoteHostClient.Status] = [:]
    /// How the attempts to reach each server go, by name: why the last failed, the next one, the one under way.
    private var tries: [String: RemoteHostClient.Tries] = [:]
    private var concerns: [String: MachineConcerns] = [:]
    private var facts: [String: MachineDetail] = [:]
    /// What each server's host told of its machine and its start on its last check, by name.
    private var checks: [String: HostCheck] = [:]
    private let answering = AnsweringServers()
    /// The reads again of what each server that came online did not tell, by name.
    private var rereading: [String: Task<Void, Never>] = [:]
    private let hostUpdates: HostUpdateBanners
    let git = ServerGitAccess()
    var agentUpdates: [String: [AgentKind: AgentVersion]] = [:]
    /// The versions they were last brought up to this run, by name: a failed update is not tried again for one.
    var agentUpdatesTried: [String: [AgentKind: AgentVersion]] = [:]
    var macAgents: [AgentKind] = []
    private var zoneChanges: (any NSObjectProtocol)?
    private let away: AwayGathering
    /// Connect a server while its card is up.
    var connecting: ConnectCard?
    /// The setup while its card is up.
    var setup: SetupCard?
    /// The setups whose card closed while their install went on, by their server's client: Continue setup… takes
    /// the install up again rather than run a second one.
    var installsGoingOn: [ObjectIdentifier: ServerSetter] = [:]
    /// The setup's card while what it opens on comes from the server.
    var opening: SetupOpener?
    /// The servers whose Restart host runs, by name.
    var restarting: Set<String> = []
    /// The sign-ins under way of servers of the list whose ssh may ask a question, by name.
    var signingIn: [String: ServerReconnector] = [:]
    /// The sheets of the places on servers: Add <project> to <server>, Remove, Logs, and what a setup put there.
    weak var places: PlaceSheets?
    /// What the windows show for the machine screens: a tab, Welcome, Settings › Machines.
    package weak var windows: (any MachineWindows)?
    /// The agents' proxy, which a setup offers to choose for the server.
    let agentProxy: AgentProxyStore?
    /// The places of every known project on each server, open or not, by its name, as Settings › Machines lists them.
    package var projects: [String: [MachineProject]] = [:] {
        didSet { if projects != oldValue { refresh() } }
    }
    /// What Settings › Machines says of this Mac but its projects: its system, Drakkar's build, the user's agents.
    package var thisMacFacts = MachineDetail() {
        didSet {
            guard thisMacFacts != oldValue else { return }
            macAgents = AgentKind.agents.filter { thisMacFacts.agents[$0] != nil }
            refresh()
        }
    }
    /// The servers' places of every known project, by its root on this Mac, as Welcome labels them.
    package var knownPlaces: [URL: [ServerPlaceName]] = [:] {
        didSet { if knownPlaces != oldValue { refresh() } }
    }
    /// Syncs the connections to the servers: Settings › Machines counts what each holds, Retry runs it again.
    let connectionsSync: ConnectionsSyncRunner?
    let serverDevices: ServerDevicesRunner?

    /// Connect a server's card: its model and the connector hold each other weakly, this holds both.
    struct ConnectCard {
        var connector: ServerConnector
        var card: ConnectServerModel
        var shown: any MachineCardShown
    }

    /// The setup's card: its model and the setter hold each other weakly, this holds both.
    struct SetupCard {
        var name: String
        var setter: ServerSetter
        var model: MachineSetupModel
        var shown: any MachineCardShown
    }

    /// The name a saved server's ssh asks its questions under, made before the ssh and kept by name.
    final class PromptRoute {
        var name: String

        init(name: String) {
            self.name = name
        }
    }

    /// The setup's card from the click to its setup: a failure there waits for Try again or Close.
    final class SetupOpener {
        var name: String
        let card: MachineSetupOpening
        let shown: any MachineCardShown
        /// The sign-in this card waits for.
        weak var signing: ServerReconnector?
        private var answer: CheckedContinuation<Bool, Never>?

        init(name: String, card: MachineSetupOpening, shown: any MachineCardShown) {
            self.name = name
            self.card = card
            self.shown = shown
        }

        /// Shows why the load failed in the card.
        ///
        /// - Returns: Whether to try again: false for Close.
        func failed(_ reason: String) async -> Bool {
            answered(false)
            card.failed(reason)
            return await withCheckedContinuation { answer = $0 }
        }

        /// Try again (true) or Close (false) of a failure.
        func answered(_ again: Bool) {
            answer?.resume(returning: again)
            answer = nil
        }
    }

    static let log = DrakkarLog(.machines)

    /// Creates the machine list over `store`; nothing connects until the store starts.
    ///
    /// The caller gives the store its list with ``link(for:client:)`` as the way to a saved server.
    ///
    /// - Parameters:
    ///   - store: The machines: it keeps the servers and their links.
    ///   - thisMac: This Mac as the list shows it.
    ///   - kit: How it reaches servers and what it shows on this Mac.
    ///   - notices: The servers' notices, which tell their troubles and what they did while this Mac was away.
    ///   - agentProxy: The agents' proxy, which a setup offers to choose for the server.
    ///   - connectionsSync: Syncs the connections to the servers.
    ///   - serverDevices: Gives the servers this Mac's paired devices.
    package init(
        store: MachineStore,
        thisMac: MachineSummary,
        kit: ServerKit,
        notices: HostNoticeRelay?,
        agentProxy: AgentProxyStore?,
        connectionsSync: ConnectionsSyncRunner?,
        serverDevices: ServerDevicesRunner?
    ) {
        self.store = store
        self.kit = kit
        self.agentProxy = agentProxy
        self.connectionsSync = connectionsSync
        self.serverDevices = serverDevices
        model = MachinesModel(thisMac: thisMac)
        marks = MachineMarks(machines: model)
        bell = MachineBell(machines: model, onRowBegan: kit.tellBellRow, onRowGone: kit.withdrawBellRow)
        linkNews = LinkNews(post: kit.tell)
        hostUpdates = HostUpdateBanners(activities: kit.activities, build: kit.build)
        away = AwayGathering(bell: bell, wait: kit.awayGathering, notify: kit.notify)
        follower.delegate = self
        answering.delegate = self
        notices?.delegate = self
        agentProxy?.serverDelegate = self
        connectionsSync?.outcomeDelegate = self
        serverDevices?.owners = self
        model.delegate = self
        zoneChanges = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tellClockToAll() }
        }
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

    /// The link of a saved server as the app starts: its ssh asks nothing by itself, since no card is up to answer; a
    /// server that needs a password, a code or a host key stays out of reach until Reconnect, Continue setup… or Sign
    /// in again… signs in with Connect a server's questions (``signIn(_:)``).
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
        let route = PromptRoute(name: saved.name)
        do throws(SSHTargetError) {
            session = try kit.makeSession(target, saved.keyFile, prompts(of: route))
        } catch {
            Self.log.error("A saved server makes no ssh target", error: error)
            return UnreachableServer(name: saved.name)
        }
        promptRoutes[saved.name] = route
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
        follower.follow(saved.name, remote)
        return remote
    }

    /// Takes a round trip the heartbeat of `remote` measured.
    ///
    /// The headers of its server's panes show the last one while its host is connected. The first comes before the
    /// handshake's answer, so it is kept until then.
    func linkMeasured(_ roundTrip: Duration, by remote: RemoteHostClient) {
        guard let name = currentName(of: remote) else { return }
        model.setRoundTrip(RoundTrip(roundTrip), of: name)
    }

    /// The name of the server whose client is `remote` now: a rename changes it, so what waited on its host looks it
    /// up again after each await; `nil` once the server is gone.
    func currentName(of remote: RemoteHostClient) -> String? {
        remotes.first { $0.value === remote }?.key
    }

    /// The servers whose automations' commands can't run in a sandbox, by name, as their hosts told.
    package var noSandbox: Set<String> {
        Set(concerns.filter { $0.value.sandbox.flatMap(SandboxWords.reason) != nil }.keys)
    }

    package var noUserNamespaces: Set<String> {
        Set(concerns.filter { ($0.value.sandbox?.userNamespaces ?? .allowed) != .allowed }.keys)
    }

    /// Takes what the window's feed of the server with the host id `host` brought: its troubles follow the `machine`
    /// notices posted and dismissed, so one the host posts or drops while connected shows at once.
    package func noticesChanged(of host: HostID, posted: [HostNotice], dismissed: [HostNotice]) {
        guard let name = store.servers.first(where: { $0.hostId == host.rawValue })?.name else { return }
        keepTroubles(troubleNotices.changed(of: name, posted: posted, dismissed: dismissed), of: name)
    }

    func signedIn(_ name: String, _ agent: AgentKind) {
        let ended = troubleNotices.signedIn(name, agent)
        guard !ended.isEmpty, let client = remotes[name]?.client else { return }
        keepTroubles(troubleNotices.troubles(of: name), of: name)
        Task {
            do {
                try await HostNotices(client: client).dismiss(ended)
            } catch {
                Self.log.error("a lost sign-in not dismissed on a server", error: error)
            }
        }
    }

    private func keepTroubles(_ troubles: Set<MachineTrouble>, of name: String) {
        var concern = concerns[name] ?? MachineConcerns()
        concern.troubles = troubles
        concern.signedOut = troubleNotices.signedOutNow(name)
        guard concern != concerns[name] else { return }
        concerns[name] = concern
        refresh()
    }

    // MARK: - Signing in

    /// Sends the questions of the ssh Connect a server signed in to, of the server saved as `name`, to its sign-ins
    /// from now on, as a saved server's go: with the card gone, nothing else answers them.
    func takePrompts(of server: ConnectedServer, savedAs name: String) {
        let route = PromptRoute(name: name)
        promptRoutes[name] = route
        server.prompts?.next = prompts(of: route)
    }

    private func prompts(of route: PromptRoute) -> AskpassHandler {
        { [weak self] prompt in await self?.answer(prompt, of: route) ?? .cancel }
    }

    /// A question of the ssh of the server of `route`: the sign-in under way shows it; none asks nothing.
    private func answer(_ prompt: AskpassPrompt, of route: PromptRoute) async -> AskpassAnswer {
        await signingIn[route.name]?.ask(prompt) ?? .cancel
    }

    /// Signs in to the server named `name` over its ssh: a question brings up Connect a server with only Connect over
    /// ssh, and the sign-in waits for the answer.
    ///
    /// - Returns: Whether it is signed in; false when the user cancelled, or ssh failed before asking anything.
    func signIn(_ name: String) async -> Bool {
        guard signingIn[name] == nil, let session = sessions[name], let saved = store.server(named: name) else {
            return false
        }
        let target = ConnectTarget(
            name: saved.name,
            address: saved.address,
            port: saved.port,
            configHost: saved.configHost
        )
        let signing = ServerReconnector(target: target, session: session, show: kit.show, onFailure: nil)
        signingIn[name] = signing
        // By the sign-in, not the name: the server may have been renamed meanwhile.
        defer { signingIn = signingIn.filter { $0.value !== signing } }
        return await signing.signIn()
    }

    /// Reconnect: a server whose ssh needs an answer signs in with the user's answers first.
    private func reconnect(_ name: String) {
        guard let link = store.link(of: name) else { return }
        guard case .needsAttention(.ssh) = statuses[name] else {
            Task { await link.reconnectNow() }
            return
        }
        Task {
            guard await signIn(name) else { return }
            await link.reconnectNow()
        }
    }

    /// Try again of a screen that waits for the server named `name`: connects again as Reconnect does, and waits for
    /// the end of that attempt.
    ///
    /// - Returns: Whether the attempt connected; false when it failed, or the sign-in it needed was not given.
    func tryAgain(_ name: String) async -> Bool {
        if case .needsAttention(.ssh) = statuses[name] {
            guard await signIn(name) else { return false }
        }
        // Re-check after await: the server may have been removed meanwhile.
        guard let remote = remotes[name] else { return false }
        return await remote.attemptNow()
    }

    /// Forgets the server named `name`: its link stops, nothing on the server is touched.
    func forget(_ name: String) async {
        if setup?.name == name { closeSetup(startingLink: false) }
        if let opener = opening, opener.name == name { closeOpening(opener) }
        signingIn[name]?.cancel()
        follower.forget(name)
        model.setRoundTrip(nil, of: name)
        troubleNotices.forget(name)
        away.forget(name)
        answering.went(name)
        rereading.removeValue(forKey: name)?.cancel()
        checks[name] = nil
        hostUpdates.forget(name)
        linkNews.forget(name)
        git.forget(name)
        agentUpdates[name] = nil
        agentUpdatesTried[name] = nil
        if let remote = remotes[name] { installsGoingOn[ObjectIdentifier(remote)] = nil }
        remotes[name] = nil
        sessions[name] = nil
        promptRoutes[name] = nil
        statuses[name] = nil
        tries[name] = nil
        concerns[name] = nil
        facts[name] = nil
        await store.remove(name)
        refresh()
    }

    /// Forgets what the old install of Drakkar on the server named `name` told, once a new install took its place:
    /// its sign-in, troubles, checks and facts come anew from the new one.
    func forgetInstall(of name: String) {
        troubleNotices.forget(name)
        away.forget(name)
        checks[name] = nil
        concerns[name] = nil
        facts[name] = nil
        git.forget(name)
        agentUpdatesTried[name] = nil
    }

    /// Renames the server named `name`, as its page asks: the list, its link and all this keeps of it go to the new
    /// name in this turn, so a server online stays online, its agents and terminals go on, and the cards, the sign-ins
    /// and the reads under way follow it.
    ///
    /// - Returns: Why it was not renamed; `nil` once it was, or when the name is its own.
    @discardableResult
    func rename(_ name: String, to typed: String) -> String? {
        if let problem = store.rename(name, to: typed) { return problem }
        let new = ServerName.trimmed(typed)
        guard new != name else { return nil }
        func move<Value>(_ values: inout [String: Value]) {
            if let value = values.removeValue(forKey: name) { values[new] = value }
        }
        move(&remotes)
        move(&sessions)
        move(&promptRoutes)
        promptRoutes[new]?.name = new
        follower.renamed(name, to: new)
        troubleNotices.renamed(name, to: new)
        move(&statuses)
        move(&tries)
        move(&concerns)
        move(&facts)
        move(&checks)
        answering.renamed(name, to: new)
        move(&rereading)
        hostUpdates.renamed(name, to: new)
        git.renamed(name, to: new)
        move(&agentUpdates)
        move(&agentUpdatesTried)
        away.renamed(name, to: new)
        move(&signingIn)
        move(&projects)
        if restarting.remove(name) != nil { restarting.insert(new) }
        linkNews.renamed(name, to: new)
        if setup?.name == name { setup?.name = new }
        if opening?.name == name { opening?.name = new }
        model.renamed(name, to: new)
        marks.renamed(name, to: new)
        bell.renamed(name, to: new)
        refresh()
        return nil
    }

    /// A link that never connects, for a server whose list is gone.
    package static func noLink(named name: String) -> any ServerLink {
        UnreachableServer(name: name)
    }

    // MARK: - Statuses

    func linkChanged(_ remote: RemoteHostClient, to tries: RemoteHostClient.Tries) {
        guard let name = currentName(of: remote), self.tries[name] != tries else { return }
        self.tries[name] = tries
        refresh()
    }

    func linkChanged(_ remote: RemoteHostClient, to status: RemoteHostClient.Status) async {
        // Re-check after await: the server may have been removed.
        guard let name = currentName(of: remote) else { return }
        let before = statuses[name]
        statuses[name] = status
        linkNews.tell(of: name, from: before, to: status)
        hostUpdates.show(of: name, status: status, hostBuild: facts[name]?.hostVersion)
        if case .online(let result) = status {
            await cameOnline(name, result, remote: remote, wasOnline: before.map(Self.isOnline) ?? false)
            // Re-check after await: the server may have been removed, renamed or gone again.
            if let name = currentName(of: remote), statuses[name].map(Self.isOnline) ?? false, let home = result.home {
                store.noteReached(
                    name,
                    ServerReach(
                        hostId: result.hostId,
                        home: URL(filePath: home, directoryHint: .isDirectory),
                        shell: result.shell,
                        scratch: result.scratch.map { URL(filePath: $0, directoryHint: .isDirectory) },
                        build: result.build
                    )
                )
            }
        } else {
            store.noteUnreached(name)
            if let before, Self.isOnline(before) { store.update(name) { $0.lastSeen = Date() } }
            // A round trip measured before the drop says nothing of the next connection.
            model.setRoundTrip(nil, of: name)
            answering.went(name)
            rereading.removeValue(forKey: name)?.cancel()
            if case .updating = status { hostUpdates.began(of: name, hostBuild: facts[name]?.hostVersion) }
        }
        refresh()
    }

    static func isOnline(_ status: RemoteHostClient.Status) -> Bool {
        if case .online = status { return true }
        return false
    }

    /// What the host tells once it answers: its id the first time, the sign-ins of its agents and its troubles.
    private func cameOnline(_ name: String, _ result: InitializeResult, remote: RemoteHostClient, wasOnline: Bool)
        async
    {
        guard !wasOnline, let saved = store.server(named: name) else { return }
        if let lastSeen = saved.lastSeen { away.answered(name, lastSeen: lastSeen) }
        store.update(name) { server in
            if server.hostId == nil { server.hostId = result.hostId.rawValue }
            server.lastSeen = Date()
        }
        var detail = facts[name] ?? MachineDetail()
        detail.architecture = result.arch
        detail.hostVersion = result.build
        facts[name] = detail
        hostUpdates.cameOnline(name)
        tellClock(to: name, remote: remote)
        answering.cameOnline(name, remote: remote)
        rereading.removeValue(forKey: name)?.cancel()
        let missing = await read(Set(HostRead.allCases), of: remote)
        // Re-check after await: the server may have been removed, renamed or gone again.
        guard let name = currentName(of: remote), store.server(named: name) != nil else { return }
        if !missing.isEmpty { readAgain(missing, of: remote, named: name) }
        lookAtGit(name)
        lookAtAgentVersions(name)
        checkPlacedOrigins(name, host: result.hostId)
    }

    /// What a server that came online tells of itself, each read on its own: one that fails keeps what was known.
    private enum HostRead: CaseIterable {
        case signIns, check, notices
    }

    /// Reads `reads` of the server of `remote` and keeps what each told.
    ///
    /// - Returns: The reads that failed; none once the server is gone.
    private func read(_ reads: Set<HostRead>, of remote: RemoteHostClient) async -> Set<HostRead> {
        var told = HostTold()
        if reads.contains(.signIns), let agents = currentName(of: remote).flatMap(store.server(named:))?.agents {
            told.signIns = await Self.answer { () async throws(HostError) in
                try await Self.signIns(of: agents, through: remote.client)
            }
        }
        if reads.contains(.check) {
            told.check = await Self.answer { () async throws(HostError) in
                try await remote.client.call(.hostCheck, Empty())
            }
        }
        // The notices last: what the feed tells after this read comes after it, with no wait between.
        if reads.contains(.notices) {
            told.standing = await Self.answer { () async throws(HostError) in
                try await HostNoticeList(client: remote.client).standing(after: nil)
            }
        }
        // Re-check after await: the server may have been removed, renamed or gone again.
        guard let name = currentName(of: remote), store.server(named: name) != nil else { return [] }
        take(told, of: name)
        let failed = reads.filter { !told.has($0) }
        if !failed.isEmpty {
            Self.log.error(
                "A server that came online did not tell all of itself",
                detail: "\(name): \(failed.map { "\($0)" }.sorted().joined(separator: ", "))"
            )
        }
        return failed
    }

    /// What the reads of a server that came online found, `nil` for each that failed.
    private struct HostTold {
        var signIns: [AgentKind: AgentAuthStatus]?
        var check: HostCheck?
        var standing: HostNoticeList.Listing?

        func has(_ read: HostRead) -> Bool {
            switch read {
            case .signIns: signIns != nil
            case .check: check != nil
            case .notices: standing != nil
            }
        }
    }

    /// How `agents` are signed in on the server of `client`; one it has not installed has no sign-in.
    ///
    /// - Throws: When the server does not answer for one of them.
    static func signIns(of agents: [AgentKind], through client: HostClient) async throws(HostError)
        -> [AgentKind: AgentAuthStatus]
    {
        var signIns: [AgentKind: AgentAuthStatus] = [:]
        for agent in agents {
            do throws(HostError) {
                signIns[agent] = try await HostAgentSetupClient(client: client, kind: agent).authStatus()
            } catch .agentSetup(agent, .notInstalled) {
                continue
            }
        }
        return signIns
    }

    /// The answer of `read`, `nil` when it failed.
    private static func answer<Value>(_ read: () async throws(HostError) -> Value) async -> Value? {
        do {
            return try await read()
        } catch {
            return nil
        }
    }

    /// Keeps what the server named `name` told; what it did not tell stays as it was.
    private func take(_ told: HostTold, of name: String) {
        if let signIns = told.signIns { updateSignIns(name, signIns) }
        if let check = told.check { updateCheck(name, check) }
        guard let standing = told.standing else { return }
        keepTroubles(troubleNotices.read(standing.notices, of: name), of: name)
    }

    /// How many times a read of a server that came online is tried in all.
    static let hostReadAttempts = 5

    /// Reads again what the server of `remote` did not tell, the waits growing, while it stays online.
    private func readAgain(_ reads: Set<HostRead>, of remote: RemoteHostClient, named name: String) {
        rereading[name]?.cancel()
        rereading[name] = Task { [weak self, rereads = kit.rereads] in
            var missing = reads
            for attempt in 1..<Self.hostReadAttempts {
                guard (try? await Task.sleep(for: rereads.delay(after: attempt))) != nil else { return }
                // Re-check after await: the server may have gone again, been removed or renamed.
                guard let self, let name = currentName(of: remote), statuses[name].map(Self.isOnline) == true
                else { return }
                missing = await read(missing, of: remote)
                if missing.isEmpty { return }
            }
            Self.log.error("A server that came online did not tell all of itself; giving up until it comes again")
        }
    }

    func workChanged() {
        refresh()
    }

    /// Gives the server's scheduler this Mac's clock: its automations fire by this Mac's time of day.
    private func tellClock(to name: String, remote: RemoteHostClient) {
        let zone = AutomationTimeZone(kit.timeZone(), from: Date())
        Task {
            do throws(AutomationStoreError) {
                try await HostAutomations(client: remote.client).setTimeZone(zone)
            } catch {
                Self.log.error("A server did not take this Mac's time zone", error: error)
            }
        }
    }

    /// This Mac's time zone changed: every server that answers takes the new one.
    private func tellClockToAll() {
        for (name, remote) in remotes where statuses[name].map(Self.isOnline) == true {
            tellClock(to: name, remote: remote)
        }
    }

    /// Takes what the server with the host id `host` posted while this Mac was not connected: the servers that come
    /// back together make one row of the bell and one notice.
    package func cameBack(host: HostID, _ summary: NoticeSummary) {
        guard summary.events > 0, let server = store.servers.first(where: { $0.hostId == host.rawValue }) else {
            return
        }
        away.cameBack(server.name, summary, savedLastSeen: server.lastSeen)
    }

    func lookAtAgentVersions(_ name: String) {
        guard let remote = remotes[name] else { return }
        Task {
            let mac = await kit.macAgentVersions()
            var statuses: [AgentKind: AgentSetupStatus] = [:]
            for agent in AgentKind.offered(for: .servers) {
                statuses[agent] = try? await HostAgentSetupClient(client: remote.client, kind: agent).status()
            }
            // Re-check after await: the server may have gone, or been renamed.
            guard let name = currentName(of: remote) else { return }
            macAgents = AgentKind.agents.filter { mac[$0] != nil }
            for (agent, status) in statuses {
                facts[name, default: MachineDetail()].agents[agent] = MachineAgentFacts(
                    version: status.current?.description,
                    sameAsThisMac: status.current != nil && status.current == mac[agent],
                    isMissing: status.current == nil
                )
            }
            refresh()
            for (agent, status) in statuses {
                guard let current = status.current, let mac = mac[agent], current < mac else { continue }
                bringUp(agent, on: name, to: mac, remote: remote)
            }
        }
    }

    /// The server named `name` took a new proxy: its setup's install of an agent that failed to download goes again.
    package func proxyChanged(of name: String) {
        guard setup?.name == name else { return }
        setup?.setter.proxyChanged()
    }

    func updateSignIns(_ name: String, _ signIns: [AgentKind: AgentAuthStatus]) {
        var known = concerns[name] ?? MachineConcerns()
        known.signIns = signIns
        concerns[name] = known
        refresh()
    }

    /// Takes the server's check as its host read it again: what its sandbox lacks may be installed since.
    func updateCheck(_ name: String, _ check: HostCheck) {
        var known = concerns[name] ?? MachineConcerns()
        known.sandbox = check.sandbox
        concerns[name] = known
        checks[name] = check
        refresh()
    }

    /// Puts the servers of the store on the screens, each with its health.
    func refresh() {
        let saved = store.servers
        model.servers = saved.map { server in
            MachineSummary(
                name: server.name,
                address: server.address,
                health: health(of: server),
                retry: MachineState.retry(of: tries[server.name], address: server.address)
            )
        }
        var mac = thisMacFacts
        mac.projects = projects[model.thisMac.name] ?? []
        var details = [model.thisMac.name: mac]
        for server in saved {
            let answers = statuses[server.name].map(Self.isOnline) ?? false
            var detail = facts[server.name] ?? MachineDetail()
            if !answers, let known = server.known { fillKnown(known, into: &detail) }
            detail.port = server.port
            detail.fromSSHConfig = server.configHost != nil
            detail.lastError = statuses[server.name].flatMap {
                MachineState.lastError(of: $0, tries: tries[server.name], address: server.address)
            }
            detail.sync = SyncFacts(
                connections: server.syncConnections,
                synced: syncedCount(of: server),
                instructions: server.syncsInstructions,
                instructed: server.agents
            )
            let shown = health(of: server)
            fillAgents(of: server, health: shown, isKnownOnly: !answers, into: &detail)
            fillMachine(of: server, health: shown, into: &detail)
            git.fill(&detail, of: server.name)
            detail.lowDisk = concerns[server.name]?.troubles.contains(.diskSpace) == true
            detail.sandbox = concerns[server.name]?.sandbox.flatMap { sandbox in
                SandboxWords.reason(sandbox).map { reason in
                    SandboxFacts(
                        reason: reason,
                        note: SandboxWords.note(sandbox),
                        isFixable: SandboxWords.isFixable(sandbox)
                    )
                }
            }
            detail.projects = projects[server.name] ?? []
            detail.setupStep = server.setupFinished ? nil : server.setupStep.flatMap(SetupStep.init(key:))
            detail.setupCardDone = server.setupCardDone == true
            detail.restarting = restarting.contains(server.name)
            if case .needsAttention(.wrongHost(let another)) = statuses[server.name] {
                detail = Self.facts(of: another, keeping: detail)
            }
            details[server.name] = detail
            if answers { keepKnown(detail, of: server) }
        }
        model.details = details
        let places = knownPlaces.mapValues { named in
            named.compactMap { place in
                model.servers.first { $0.name == place.server }.map { MachinePlace(machine: $0, path: place.path) }
            }
        }
        if model.places != places { model.places = places }
        bell.noteRows()
        // Every pane on a server reaches it the same way, whichever copy of a place it runs in.
        var links: [String: PaneLink] = [:]
        for server in saved {
            links[server.name] = MachineState.link(
                of: statuses[server.name] ?? .stopped,
                concerns: concerns(of: server),
                lastSeen: server.lastSeen
            )
        }
        if marks.links != links { marks.links = links }
    }

    private func fillAgents(
        of server: SavedServer,
        health: MachineHealth,
        isKnownOnly: Bool,
        into detail: inout MachineDetail
    ) {
        detail.offeredAgents = macAgents
        for agent in server.agents {
            if detail.agents[agent] == nil { detail.agents[agent] = MachineAgentFacts() }
            guard let method = server[agent]?.signInMethod else { continue }
            var signIn = signInFacts(of: agent, on: server, method: method, health: health)
            // The account is read once the host answers: until then, the one it told last.
            if isKnownOnly, method == .account, signIn.account == nil {
                signIn.account = server.known?[agent]?.account
            }
            detail.agents[agent, default: MachineAgentFacts()].signIn = signIn
        }
    }

    /// The panel of a server where another install answers: what the old install told is not the server's any more, so
    /// only what this Mac keeps stays, with the build of the install that answers when it told one.
    static func facts(of another: RemoteHostClient.AnotherHost, keeping detail: MachineDetail) -> MachineDetail {
        var shown = MachineDetail()
        shown.port = detail.port
        shown.fromSSHConfig = detail.fromSSHConfig
        shown.lastError = detail.lastError
        shown.sync = detail.sync
        shown.projects = detail.projects
        shown.setupStep = detail.setupStep
        shown.setupCardDone = detail.setupCardDone
        shown.hostVersion = another.build
        return shown
    }

    /// What the server's host told of its machine, and of its own run and update, as the panel and the list tell it.
    private func fillMachine(of server: SavedServer, health: MachineHealth, into detail: inout MachineDetail) {
        let name = server.name
        let now = Date()
        if let machine = checks[name]?.machine {
            detail.system = machine.system
            detail.noSystemd = machine.systemd == false
            detail.homeSharedWith = machine.homeSharedWith ?? 0
            detail.timeZone = machine.timeZone
        }
        switch health {
        case .offline(let since):
            detail.asOf = since
            detail.uptime = nil
            detail.workingAgents = 0
        case .connecting, .updating:
            detail.uptime = nil
            detail.workingAgents = 0
        default:
            detail.asOf = nil
            detail.uptime = checks[name]?.startedAt.map { MachineTime.span(from: $0.date, to: now) }
            detail.workingAgents = answering.agentsWorking(on: name)
        }
        detail.connectedFor = answering.connected(name).map { MachineTime.span(from: $0, to: now) }
        if case .updating = health {
            detail.updating = hostUpdates.update(of: name, hostBuild: detail.hostVersion)
        } else {
            detail.updating = nil
        }
        for (agent, to) in agentUpdates[name] ?? [:] { detail.agents[agent]?.updatingTo = "\(to)" }
    }

    /// The sign-in of `agent` as the server's panel tells it: a token's end, or how many days it has left near it; the
    /// day a sign-in expired.
    private func signInFacts(
        of agent: AgentKind,
        on server: SavedServer,
        method: AgentSignInMethod,
        health: MachineHealth
    ) -> SignInFacts {
        let concerns = concerns(of: server)
        let signIn = concerns.signIns[agent]
        var facts = SignInFacts(method: method, account: signIn?.email)
        let tokenEnd =
            method == .token ? server[agent]?.tokenSince?.addingTimeInterval(MachineState.tokenLifetime) : nil
        if health.signedOut.contains(agent) {
            let ended = [tokenEnd, signIn?.expiresAt].compactMap(\.self).filter { $0 <= Date() }.min()
            facts.expiredOn = (ended ?? troubleNotices.signedOut(server.name, agent)).map { MachineTime.day($0) }
        } else if case .attention(.signInExpiring(agent, let days, _)) = health, method == .token {
            facts.daysLeft = days
        } else {
            facts.until = tokenEnd.map { MachineTime.longDay($0) }
        }
        return facts
    }

    private func syncInstructions(_ isOn: Bool, to name: String) {
        store.update(name) { server in
            for agent in server.agents { server[agent]?.syncsInstructions = isOn }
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
        for agent in server.agents { concerns.tokenSince[agent] = server[agent]?.tokenSince }
        concerns.signedOut = troubleNotices.signedOutNow(server.name).intersection(server.agents)
        // A server of one agent is signed in once its setup is done: with none it is of no use.
        if server.agents.count > 1 {
            concerns.unsigned = Set(server.agents.filter { server[$0]?.signInMethod == nil })
        }
        concerns.setupFinished = server.setupFinished
        // A project there whose origin its git does not reach: agents work, push and clone do not.
        if git.deniesAnOrigin(server.name) { concerns.troubles.insert(.gitAccess) }
        return concerns
    }

    // MARK: - What the user asks

    package func perform(_ action: MachineAction) {
        switch action {
        case .connectServer:
            connectServer()
        case .reconnect(let name):
            reconnect(name)
        case .continueSetup(let name):
            continueSetup(name, resumed: resumeOfSetup(name))
        case .signIn(let name, let agent):
            continueSetup(name, resumed: .card(.signIn(agent)))
        case .installAgent(let name, let agent):
            continueSetup(name, resumed: .step(.requirements, installs: true, adding: agent))
        case .addTo(let project, let name):
            places?.addTo(projectAt: project, on: name)
        case .removeFrom(let project, let name):
            places?.removeFrom(projectAt: project, on: name)
        case .setSyncConnections(let name, let on):
            store.update(name) { $0.syncConnections = on }
            refresh()
        case .setSyncInstructions(let name, let on):
            syncInstructions(on, to: name)
            refresh()
        case .updateDrakkar, .rename, .remove, .restartHost, .logs, .showKey, .changeCommitIdentity, .addProject,
            .fixSandbox, .retrySync, .askToRemove, .askToUseServer, .useServer, .changeProxy:
            // Change… of the proxy: the Settings window opens its Proxy page itself.
            performInPanel(action)
        }
    }
}

/// A project's place on a server as Welcome names it: the server and the folder there.
package struct ServerPlaceName: Hashable, Sendable {
    package var server: String
    /// The folder, `~` for the server's home.
    package var path: String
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

    func giveUpSilentControl(unless answers: @Sendable () async -> Bool) async -> Bool {
        await session.giveUpSilentControl(unless: answers)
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

extension ServerMachines: LinkFollowerDelegate, AnsweringServersDelegate {}

extension ServerMachines: HostNoticeRelayDelegate, ServerProxyDelegate, ConnectionsSyncOutcomeDelegate, MachineActing {
    package func connectionsSyncChanged() {
        refresh()
    }
}
