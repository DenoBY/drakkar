import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import Foundation

nonisolated package struct MacAgent: Sendable {
    /// What of its settings goes to a server, in the agent's own format, and what stays with why.
    nonisolated package struct Settings: Sendable {
        package var carried: JSONValue
        package var left: [AgentSettingsSkip]

        package init(carried: JSONValue, left: [AgentSettingsSkip]) {
            self.carried = carried
            self.left = left
        }
    }

    package var version: AgentVersion?
    package var instructions: @Sendable () async throws -> [AgentInstructionFile]
    /// `nil` for an agent whose settings all stay on the Mac.
    package var settings: @Sendable () async throws -> Settings?

    package init(
        version: AgentVersion?,
        instructions: @escaping @Sendable () async throws -> [AgentInstructionFile],
        settings: @escaping @Sendable () async throws -> Settings? = { nil }
    ) {
        self.version = version
        self.instructions = instructions
        self.settings = settings
    }
}

/// What the setup of a server takes from this Mac.
package struct MacSide: Sendable {
    package var agents: [AgentKind: MacAgent]
    /// Gives the server of the name, through its client, the proxy it gets from Drakkar (Settings › Proxy), after any
    /// send under way to it; returns once its host took it or refused.
    package var giveProxy: @Sendable (_ server: String, _ client: HostClient) async -> Void
    /// This Mac's projects with their origins: their hostings, with the common ones, are where the server's key goes.
    package var origins: [ProjectOrigin]
    /// The projects the setup offers to put on the server first.
    package var projects: [SetupProjectChoice]
    /// This Mac's git `user.name` and `user.email`.
    package var commitName: String
    package var commitEmail: String

    package init(
        agents: [AgentKind: MacAgent],
        giveProxy: @escaping @Sendable (_ server: String, _ client: HostClient) async -> Void = { _, _ in },
        origins: [ProjectOrigin] = [],
        projects: [SetupProjectChoice] = [],
        commitName: String = "",
        commitEmail: String = ""
    ) {
        self.agents = agents
        self.giveProxy = giveProxy
        self.origins = origins
        self.projects = projects
        self.commitName = commitName
        self.commitEmail = commitEmail
    }
}

/// What the machine list keeps of a setup: the machine's sign-in, consents and git, and what comes after the card.
@MainActor
package protocol ServerSetterDelegate: AnyObject {
    /// The name the server of `setter` goes by now, which a rename during the setup changes; `nil` once it left the
    /// list.
    func currentName(of setter: ServerSetter) -> String?
    func setter(_ setter: ServerSetter, puts agents: [AgentKind])
    /// Takes a sign-in that took: the machine keeps how, and since when for a token.
    func setter(_ setter: ServerSetter, signedIn agent: AgentKind, _ method: AgentSignInMethod, at date: Date)
    /// Takes a sign-in the server had before the setup looked: the machine keeps how, unless it knows.
    func setter(_ setter: ServerSetter, found method: AgentSignInMethod, signInOf agent: AgentKind)
    /// Takes the step of an agent signed in left forward: the machine keeps the user's consents, and is set up.
    func setter(_ setter: ServerSetter, keptSyncOf agent: AgentKind, instructions: Bool, connections: Bool)
    /// Add <project>… of the first project.
    func setter(_ setter: ServerSetter, addsProject project: String)
    /// Takes an install that put the agent on the server, or found it there.
    func agentInstalled(by setter: ServerSetter)
    /// Takes how the server's git reaches a hosting, as a Check access found: Settings › Machines shows it too.
    func setter(_ setter: ServerSetter, checked access: GitHosting.Access, of hosting: String)
    /// Takes the commits' name and email the server's git has after it took them.
    func setter(_ setter: ServerSetter, setIdentity identity: GitIdentity)
}

/// The setup of a server after Connect a server, over its ssh and its host: the requirements and their fixes, the
/// install of `drakkar-host` and the agents, their sign-ins, instructions and settings from this Mac, the server's git key and access.
///
/// It holds the card's model weakly: whoever shows the card holds both, and holds the setter alone while an install
/// goes on after its card closed.
package final class ServerSetter: MachineSetting {
    /// The card it tells what happens.
    package weak var model: MachineSetupModel?
    /// Keeps what the setup did to the machine; `nil` keeps nothing.
    private weak var delegate: (any ServerSetterDelegate)?
    /// Whether Continue on Git access puts the name and email typed in place of what the server's git has: true for a
    /// setup opened from Settings › Machines, whose fields show the server's own; a first setup only fills what is
    /// missing.
    var replacesIdentity = false

    /// The server, with its look as the setup's card last opened.
    var server: ConnectedServer
    let remote: RemoteHostClient
    private let installer: any HostInstalling & ServerChecking
    private let build: String
    private let mac: MacSide
    private let git: HostGitAccess
    private var installing: Task<Void, Never>?
    /// What the install did so far, kept here for a card opened again while it runs.
    private var installItems: [InstallItem] = [] {
        didSet { model?.installItems = installItems }
    }
    private var isLookingAtSignIns = false {
        didSet { model?.isLookingAtSignIns = isLookingAtSignIns }
    }
    var signInLookLimit: Duration = .seconds(15)
    private var agents: [AgentKind] = []
    private var logins: [AgentKind: (id: UUID, task: Task<Void, Never>)] = [:]
    /// What of this Mac's settings of each agent stayed on the Mac at the last sync, by key, with why.
    package private(set) var settingsLeft: [AgentKind: [AgentSettingsSkip]] = [:]
    /// How long the host may take to answer after the install: it may install itself too.
    static let onlineLimit: Duration = .seconds(180)
    private static let log = DrakkarLog(.machines)

    /// Creates the setup of a server Connect a server reached.
    ///
    /// - Parameters:
    ///   - server: The server, its ssh signed in and its first look.
    ///   - remote: The machine's client over that ssh, not started yet or started.
    ///   - installer: Puts this build's host on the server.
    ///   - build: This build, the host's folder on the server.
    ///   - mac: What the setup takes from this Mac.
    ///   - delegate: Keeps what the setup did to the machine; `nil` keeps nothing.
    package init(
        server: ConnectedServer,
        remote: RemoteHostClient,
        installer: any HostInstalling & ServerChecking,
        build: String,
        mac: MacSide,
        delegate: (any ServerSetterDelegate)?
    ) {
        self.delegate = delegate
        self.server = server
        self.remote = remote
        self.installer = installer
        self.build = build
        self.mac = mac
        git = HostGitAccess(client: remote.client)
    }

    private func client(of agent: AgentKind) -> HostAgentSetupClient {
        HostAgentSetupClient(client: remote.client, kind: agent)
    }

    /// The agents a server can get: this Mac's, or the one there always was when it has none, in its newest version.
    private var offeredAgents: [AgentKind] {
        let offered = AgentKind.agents.filter { mac.agents[$0] != nil }
        return offered.isEmpty ? [.impliedAgent] : offered
    }

    /// The card's model for the `chosen` agents, those the server was given; `nil` offers all of this Mac's.
    package func makeModel(chosen: [AgentKind]? = nil) -> MachineSetupModel {
        // One the server has goes on there though this Mac no longer has it.
        let offered = AgentKind.agents.filter { offeredAgents.contains($0) || chosen?.contains($0) == true }
        let requirements = requirements(for: chosen ?? offered)
        let model = MachineSetupModel(
            machine: server.target.name,
            subtitle: requirements.subtitle(address: server.target.address),
            requirements: requirements.lines,
            agents: offered,
            chosen: chosen,
            setting: self
        )
        model.hostings = GitHostings.of(mac.origins)
        model.commitName = mac.commitName
        model.commitEmail = mac.commitEmail
        model.projects = mac.projects
        model.installItems = installItems
        model.isLookingAtSignIns = isLookingAtSignIns
        self.model = model
        return model
    }

    // MARK: - Requirements

    private func requirements(for agents: [AgentKind]) -> ServerRequirements {
        ServerRequirements(server.check, machine: server.target.name, agents: agents)
    }

    package func fix(_ requirement: ServerRequirement.Kind, sudoPassword: String) {
        guard let command = requirements(for: model?.agents ?? offeredAgents).fix(requirement) else {
            model?.fixed(requirement, failure: "No command fixes it on this server.")
            return
        }
        let session = server.session
        Task {
            do {
                let run = try await session.run(
                    command.run,
                    input: Array((sudoPassword + "\n").utf8),
                    limit: .seconds(600)
                )
                let printed = run.errors.isEmpty ? run.output : run.errors
                model?.fixed(requirement, failure: run.status == 0 ? nil : Self.lastLines(printed))
            } catch {
                model?.fixed(requirement, failure: ErrorText.of(error))
            }
        }
    }

    package var looksAtSudo: Bool { true }

    package func fixWithoutPassword(_ requirement: ServerRequirement.Kind) async -> Bool {
        // `sudo -n` fails rather than ask: root and NOPASSWD pass, a password to type does not.
        let sudo = RemoteCommand(["sudo", "-n", "true"])
        let probe = try? await server.session.run(sudo, input: [], limit: .seconds(15))
        guard probe?.status == 0 else { return false }
        fix(requirement, sudoPassword: "")
        return true
    }

    package func checkAgain() {
        Task {
            do {
                let check = try await installer.check()
                server.check = check
                model?.requirements = requirements(for: model?.agents ?? offeredAgents).lines
            } catch {
                Self.log.error("check again failed", error: error)
            }
        }
    }

    // MARK: - Install

    /// True while the install, or the install of an agent again after a new proxy, runs, and Cancel setup did not
    /// stop it.
    var isInstalling: Bool { installing.map { !$0.isCancelled } ?? false }

    package func install(_ agents: [AgentKind]) {
        guard installing == nil else { return }
        self.agents = agents
        delegate?.setter(self, puts: agents)
        installing = Task {
            await runInstall()
            installing = nil
        }
    }

    private enum Item: Hashable {
        case upload, start
        case agent(AgentKind)
    }

    private func index(of item: Item) -> Int? {
        switch item {
        case .upload: installItems.indices.first
        case .start: installItems.indices.dropFirst().first
        case .agent(let agent): installItems.firstIndex { $0.agent == agent }
        }
    }

    private func makeItems(_ progress: InstallItem.Progress = .waiting, version: (AgentKind) -> AgentVersion?)
        -> [InstallItem]
    {
        [
            InstallItem("Install Drakkar on the server", detail: build, progress: progress),
            InstallItem(
                "Start Drakkar on the server",
                detail: server.check.systemd ? "keeps running after you log out" : "until the server restarts",
                progress: progress
            ),
        ]
            + agents.map { agent in
                InstallItem(Self.title(of: agent, version(agent)), progress: progress, agent: agent)
            }
    }

    private static func title(of agent: AgentKind, _ version: AgentVersion?) -> String {
        ["Install", agent.productName, version?.description].compactMap(\.self).joined(separator: " ")
    }

    private func runInstall() async {
        installItems = makeItems { mac.agents[$0]?.version }
        set(.upload, .running(0))
        do {
            try await installer.install()
        } catch {
            set(.upload, .failed(ErrorText.of(error)))
            return
        }
        set(.upload, .done, detail: build)
        set(.start, .running(0))
        if let failure = await connect() {
            set(.start, .failed(failure))
            return
        }
        set(.start, .done)
        for agent in agents {
            do {
                try await syncSettings(of: agent)
            } catch {
                Self.log.error("settings of \(agent.productName) to a server", error: error)
            }
        }
        await installAndGoOn(agents)
    }

    /// Gives the server its proxy, installs `agents` through it one after another, and goes on to the sign-ins and git
    /// once one is in.
    private func installAndGoOn(_ agents: [AgentKind]) async {
        isLookingAtSignIns = true
        defer { isLookingAtSignIns = false }
        // The downloads and the sign-ins go through the server's proxy.
        await giveProxy()
        var isAnyIn = false
        for agent in agents where await install(agent) { isAnyIn = true }
        guard isAnyIn, !Task.isCancelled else { return }
        delegate?.agentInstalled(by: self)
        await lookAtSignIns()
        await prepareGit()
    }

    private func giveProxy() async {
        await mac.giveProxy(delegate?.currentName(of: self) ?? server.target.name, remote.client)
    }

    /// Installs again, after the server's proxy changed, the agents whose install failed to download.
    ///
    /// The proxy is what likely failed them. Nothing while an install runs or once they are in.
    package func proxyChanged() {
        let failed = installItems.filter(\.downloadFailed).compactMap(\.agent)
        guard installing == nil, !failed.isEmpty else { return }
        installing = Task {
            await installAndGoOn(failed)
            installing = nil
        }
    }

    /// Starts the machine's client and waits for its host to answer.
    ///
    /// - Returns: Why it did not, `nil` once online.
    private func connect() async -> String? {
        await remote.start()
        if case .needsAttention = await remote.status { await remote.reconnectNow() }
        let statuses = await remote.statuses()
        let watch = Task { () -> String? in
            for await status in statuses {
                switch status {
                case .online: return nil
                case .needsAttention(let problem): return MachineState.words(of: problem)
                case .stopped, .connecting, .reconnecting, .offline, .updating: continue
                }
            }
            // The limit passed, the client stopped or the setup was cancelled.
            return "drakkar-host did not answer."
        }
        let limit = Task {
            try? await Task.sleep(for: Self.onlineLimit)
            watch.cancel()
        }
        defer { limit.cancel() }
        return await withTaskCancellationHandler {
            await watch.value
        } onCancel: {
            watch.cancel()
        }
    }

    /// Installs this Mac's version of `agent` on the server, unless it has it.
    ///
    /// - Returns: Whether the server has it now.
    private func install(_ agent: AgentKind) async -> Bool {
        set(.agent(agent), .running(0))
        let client = client(of: agent)
        let wanted = mac.agents[agent]?.version
        if let wanted, let current = try? await client.status().current, current >= wanted {
            set(.agent(agent), .done, detail: "already there")
            return true
        }
        for await line in client.install(wanted) {
            switch line {
            case .downloading(let version, let received, let total):
                rename(agent, version)
                set(.agent(agent), .running(total > 0 ? Double(received) / Double(total) : 0))
            case .installed(let version):
                rename(agent, version)
                set(.agent(agent), .done)
                return true
            case .failed(let failure):
                set(.agent(agent), .failed(failure.sentence(of: agent)))
                if case .downloadFailed = failure, let index = index(of: .agent(agent)) {
                    installItems[index].downloadFailed = true
                }
                return false
            }
        }
        set(.agent(agent), .interrupted("connection lost"))
        return false
    }

    private func rename(_ agent: AgentKind, _ version: AgentVersion) {
        guard let index = index(of: .agent(agent)) else { return }
        installItems[index].title = Self.title(of: agent, version)
    }

    private func set(_ item: Item, _ progress: InstallItem.Progress, detail: String? = nil) {
        guard let index = index(of: item) else { return }
        installItems[index].progress = progress
        installItems[index].downloadFailed = false
        if let detail { installItems[index].detail = detail }
    }

    // MARK: - Sign-in

    /// Shows the sign-ins the server has; without one, asks the account's page of the first ahead.
    private func lookAtSignIns() async {
        let limit = Task { [weak self, signInLookLimit] in
            guard (try? await Task.sleep(for: signInLookLimit)) != nil else { return }
            self?.isLookingAtSignIns = false
        }
        for agent in agents { await lookAtSignIn(of: agent) }
        limit.cancel()
        isLookingAtSignIns = false
        guard let first = model?.steps.lazy.compactMap(\.signInAgent).first, let signIn = model?.signIn(of: first),
            signIn.choosesWay,
            signIn.way?.paste != nil
        else { return }
        prepareSignIn(of: first, signIn.method)
    }

    private func lookAtSignIn(of agent: AgentKind) async {
        guard let status = try? await client(of: agent).authStatus(), status.signedIn else { return }
        let found = Self.signedIn(agent, status)
        delegate?.setter(self, found: found.method, signInOf: agent)
        model?.signIn(of: agent)?.signedIn = found
    }

    package func prepareSignIn(of agent: AgentKind, _ method: AgentSignInMethod?) {
        if method == .account { startLogin(of: agent) } else { stopLogin(of: agent) }
    }

    package func signIn(_ agent: AgentKind, _ method: AgentSignInMethod, secret: String) {
        let client = client(of: agent)
        Task {
            do throws(HostError) {
                switch method {
                case .account:
                    guard let login = logins[agent] else {
                        startLogin(of: agent)
                        model?.signInFailed(agent, .words(AgentSetupFailure.noSignIn.sentence(of: agent)))
                        return
                    }
                    // The login's lines tell the end.
                    try await client.submit(secret, to: login.id)
                case .token:
                    try await client.setToken(.oauthToken, secret)
                    await tookSignIn(of: agent, .token)
                case .apiKey:
                    try await client.setToken(.apiKey, secret)
                    await tookSignIn(of: agent, .apiKey)
                }
            } catch {
                model?.signInFailed(agent, .words(ErrorText.of(error)))
            }
        }
    }

    private func startLogin(of agent: AgentKind) {
        guard logins[agent] == nil, model?.signIn(of: agent)?.choosesWay != false else { return }
        let asksForCode = model?.signIn(of: agent)?.way?.paste == nil
        let id = UUID()
        let task = Task { [weak self] in
            // A sign-in the server was refused goes again once its proxy changed: the change first.
            if asksForCode { await self?.giveProxy() }
            guard !Task.isCancelled, let self else { return }
            let login = client(of: agent).login(id)
            for await line in login {
                switch line {
                case .signInPage(let page): model?.signIn(of: agent)?.page = page
                case .waitingForCode: break
                case .enterCode(let code, let page, let expiresAt):
                    model?.signIn(of: agent)?.code = AgentSignInCode(code, page: page, expiresAt: expiresAt)
                case .signedIn: await tookSignIn(of: agent, .account)
                case .failed(let failure): model?.signInFailed(agent, Self.told(failure, of: agent))
                }
            }
            if logins[agent]?.id == id { logins[agent] = nil }
        }
        logins[agent] = (id, task)
    }

    private static func told(_ failure: AgentSetupFailure, of agent: AgentKind) -> AgentSignInFailure {
        let words = failure.sentence(of: agent)
        if case .refusedByMaker = failure { return .refusedServer(words) }
        return .words(words)
    }

    private func stopLogin(of agent: AgentKind) {
        logins.removeValue(forKey: agent)?.task.cancel()
        model?.signIn(of: agent)?.page = nil
        model?.signIn(of: agent)?.code = nil
    }

    private func tookSignIn(of agent: AgentKind, _ method: AgentSignInMethod) async {
        guard let status = try? await client(of: agent).authStatus(), status.signedIn else {
            model?.signInFailed(
                agent,
                .words("\(agent.productName) on \(server.target.name) is still not signed in.")
            )
            return
        }
        delegate?.setter(self, signedIn: agent, method, at: Date())
        model?.signedIn(agent, Self.signedIn(agent, status))
    }

    static func signedIn(_ agent: AgentKind, _ status: AgentAuthStatus) -> AgentSignedIn {
        let method = MachineState.method(of: status.method) ?? .account
        return AgentSignedIn(account: status.email ?? agent.title(of: method), method: method)
    }

    // MARK: - Sync

    package func keepSync(of agent: AgentKind, instructions: Bool, connections: Bool) {
        delegate?.setter(self, keptSyncOf: agent, instructions: instructions, connections: connections)
        guard instructions else { return }
        Task {
            do {
                try await syncInstructions(of: agent)
            } catch {
                Self.log.error("instructions of \(agent.productName) to a server", error: error)
            }
        }
    }

    /// Makes the server's instructions of `agent` this Mac's: the bytes go only for what the server lacks.
    private func syncInstructions(of agent: AgentKind) async throws {
        guard let files = try await mac.agents[agent]?.instructions() else { return }
        let client = client(of: agent)
        let have = try await client.instructions().files
        var sent = files.map { file in
            var file = file
            if have[file.path] == file.sha256 { file.content = nil }
            return file
        }
        let result = try await client.syncInstructions(sent)
        if !result.refused.isEmpty {
            Self.log.notice(
                "instructions of \(agent.productName): the server refused \(result.refused.count)",
                detail: result.refused.joined(separator: ", ")
            )
        }
        guard !result.missing.isEmpty else { return }
        let missing = Set(result.missing)
        sent = files.map { file in
            var file = file
            if !missing.contains(file.path), have[file.path] == file.sha256 { file.content = nil }
            return file
        }
        _ = try await client.syncInstructions(sent)
    }

    /// Gives the server what of this Mac's settings of `agent` a server takes: the rest never leaves the Mac.
    private func syncSettings(of agent: AgentKind) async throws {
        guard let settings = try await mac.agents[agent]?.settings() else { return }
        let refused = try await client(of: agent).syncSettings(settings.carried).skipped
        let kept = Set(settings.left.map(\.key))
        let left = settings.left + refused.filter { !kept.contains($0.key) }
        settingsLeft[agent] = left
        guard !left.isEmpty else { return }
        Self.log.notice(
            "settings of \(agent.productName): \(left.count) keys stayed on the Mac",
            detail: left.map { "\($0.key) (\($0.reason.rawValue))" }.joined(separator: ", ")
        )
    }

    // MARK: - Git

    /// Shows the server's key, made when it has none unless `makingKey` is false, and the commits' name and email it
    /// has.
    private func prepareGit(makingKey: Bool = true) async {
        do {
            let status = try await git.status()
            if let key = status.key {
                model?.serverKey = key.publicKey
            } else if makingKey {
                model?.serverKey = try await git.createKey().publicKey
            }
            if let name = status.identity.name { model?.commitName = name }
            if let email = status.identity.email { model?.commitEmail = email }
        } catch {
            Self.log.error("git access of a server", error: error)
        }
    }

    package func checkAccess(_ hosting: String) {
        guard let origin = mac.origins.first(where: { GitHostings.host(of: $0.origin) == hosting })?.origin else {
            model?.accessChecked(hosting, .denied("No project's origin is on \(hosting)."))
            return
        }
        Task {
            let access: GitHosting.Access
            do {
                access = try await self.access(to: hosting, by: origin)
            } catch {
                access = .denied(ErrorText.of(error))
            }
            model?.accessChecked(hosting, access)
            delegate?.setter(self, checked: access, of: hosting)
        }
    }

    /// How the server's git reaches `hosting`, by `git ls-remote` of `origin`, one of its projects' origins.
    ///
    /// A common hosting that refuses that repository still tells by its ssh greeting whether it took the key, as when
    /// the repository is someone else's.
    private func access(to hosting: String, by origin: String) async throws -> GitHosting.Access {
        let remote = try await git.status(checking: origin).remote
        if case .reachable = remote { return .fetchAndPush }
        guard GitAccessCall.greetingHostings.contains(hosting),
            case .reachable = try? await git.checkHosting(hosting)
        else { return GitHostings.access(remote) }
        return .keyAccepted
    }

    package func setIdentity(name: String, email: String) {
        let replacing = replacesIdentity
        Task {
            do {
                let identity = try await git.setIdentity(name: name, email: email, replacing: replacing)
                delegate?.setter(self, setIdentity: identity)
            } catch {
                Self.log.error("commit identity of a server", error: error)
            }
        }
    }

    // MARK: - Opened from Settings › Machines

    /// Opens the setup of a server in the list at `step`, as Continue setup… does: the install and the sign-in show
    /// what the server has, Git access its key and identity.
    ///
    /// - Parameter step: The step the card opens at.
    package func resume(at step: SetupStep) async {
        replacesIdentity = true
        agents = model?.agents ?? []
        let isPastInstall = step != .requirements && step != .install
        if isPastInstall, !isInstalling {
            var versions: [AgentKind: AgentVersion] = [:]
            for agent in agents { versions[agent] = try? await client(of: agent).status().current }
            // An agent the server was given and does not have is not signed in either: Install… puts it there.
            agents = agents.filter { versions[$0] != nil || agents.count == 1 }
            installItems = makeItems(.done) { versions[$0] }
        }
        if isPastInstall {
            for agent in agents { await lookAtSignIn(of: agent) }
            // A setup taken up before Git access still reaches it: its key is there to show once the sign-in is done.
            await prepareGit()
        }
        model?.resume(at: step)
    }

    /// Opens the card of `task` of a server set up before, as a link of its page does: Git access shows the server's
    /// key, made when it has none, Commits as the name and email the server's git has, a sign-in the one
    /// found.
    func openCard(_ task: SetupTask) async {
        replacesIdentity = true
        switch task {
        case .gitAccess:
            await prepareGit()
        case .commits:
            await prepareGit(makingKey: false)
        case .signIn(let agent):
            await lookAtSignIn(of: agent)
        case .addProject, .fix:
            break
        }
        model?.openCard(task)
    }

    // MARK: - Project

    package func addProject(_ name: String) {
        delegate?.setter(self, addsProject: name)
    }

    package func close() {
        // A sign-in on the server waits for its code with no end of its own.
        for agent in Array(logins.keys) { stopLogin(of: agent) }
    }

    /// Cancel setup: the install under way stops, and so does a sign-in waiting for its code.
    ///
    /// - Returns: Whether the server has nothing of Drakkar: no install ran from the card, and its first look found no
    ///   host there.
    func stop() -> Bool {
        let installed = installing != nil || !installItems.isEmpty
        installing?.cancel()
        for agent in Array(logins.keys) { stopLogin(of: agent) }
        return !installed && server.check.installedBuilds.isEmpty
    }

    private static func lastLines(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")
    }
}
