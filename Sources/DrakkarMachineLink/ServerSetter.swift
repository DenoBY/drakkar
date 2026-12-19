import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import Foundation

/// What the setup of a server takes from this Mac.
package struct MacSide: Sendable {
    /// This Mac's Claude Code: the server gets the same; `nil` gives it the newest released.
    package var claudeVersion: ClaudeVersion?
    /// The user's instructions in `~/.claude`, with their bytes.
    package var instructions: @Sendable () async throws -> [ClaudeInstructionFile]
    /// The user's `settings.json` of Claude Code, `nil` without one.
    package var settings: @Sendable () async throws -> JSONValue?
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
        claudeVersion: ClaudeVersion?,
        instructions: @escaping @Sendable () async throws -> [ClaudeInstructionFile],
        settings: @escaping @Sendable () async throws -> JSONValue?,
        giveProxy: @escaping @Sendable (_ server: String, _ client: HostClient) async -> Void = { _, _ in },
        origins: [ProjectOrigin] = [],
        projects: [SetupProjectChoice] = [],
        commitName: String = "",
        commitEmail: String = ""
    ) {
        self.claudeVersion = claudeVersion
        self.instructions = instructions
        self.settings = settings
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
    /// Takes a sign-in that took: the machine keeps how, and since when for a setup-token.
    func setter(_ setter: ServerSetter, signedIn method: ClaudeSignInMethod, at date: Date)
    /// Takes the sign-in step left forward: the machine keeps the user's consents.
    func setter(_ setter: ServerSetter, keptSync instructions: Bool, connections: Bool)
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
/// install of `drakkar-host` and Claude Code, the Claude sign-in, the instructions and `settings.json` from this
/// Mac, the server's git key and access.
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
    private let claude: HostAgentSetupClient
    private let git: HostGitAccess
    private var installing: Task<Void, Never>?
    /// What the install did so far, kept here for a card opened again while it runs.
    private var installItems: [InstallItem] = [] {
        didSet { model?.installItems = installItems }
    }
    /// Whether the last install of Claude Code failed to download it, which a new proxy may fix.
    private var claudeDownloadFailed = false {
        didSet { model?.claudeDownloadFailed = claudeDownloadFailed }
    }
    private var login: (id: UUID, task: Task<Void, Never>)?
    /// What of this Mac's `settings.json` stayed on the Mac at the last sync, by key, with why.
    package private(set) var settingsLeft: [ClaudeSettingsSkip] = []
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
        claude = HostAgentSetupClient(client: remote.client, kind: .serverAgent)
        git = HostGitAccess(client: remote.client)
    }

    /// The card's model, its requirements from the first look and what comes from this Mac filled in.
    package func makeModel() -> MachineSetupModel {
        let requirements = ServerRequirements(server.check, machine: server.target.name)
        let model = MachineSetupModel(
            machine: server.target.name,
            subtitle: requirements.subtitle(address: server.target.address),
            requirements: requirements.lines,
            setting: self
        )
        model.hostings = GitHostings.of(mac.origins)
        model.commitName = mac.commitName
        model.commitEmail = mac.commitEmail
        model.projects = mac.projects
        model.installItems = installItems
        model.claudeDownloadFailed = claudeDownloadFailed
        self.model = model
        return model
    }

    // MARK: - Requirements

    package func fix(_ requirement: ServerRequirement.Kind, sudoPassword: String) {
        guard let command = ServerRequirements(server.check).fix(requirement) else {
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
                model?.requirements = ServerRequirements(check).lines
            } catch {
                Self.log.error("check again failed", error: error)
            }
        }
    }

    // MARK: - Install

    /// True while the install, or the install of Claude Code again after a new proxy, runs, and Cancel setup did not
    /// stop it.
    var isInstalling: Bool { installing.map { !$0.isCancelled } ?? false }

    package func install() {
        guard installing == nil else { return }
        installing = Task {
            await runInstall()
            installing = nil
        }
    }

    private enum Item: Int {
        case upload, start, claude
    }

    private func runInstall() async {
        installItems = [
            InstallItem("Install Drakkar on the server", detail: build),
            InstallItem(
                "Start Drakkar on the server",
                detail: server.check.systemd ? "keeps running after you log out" : "until the server restarts"
            ),
            InstallItem("Install Claude Code \(mac.claudeVersion.map(String.init(describing:)) ?? "")"),
        ]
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
        do {
            try await syncSettings()
        } catch {
            Self.log.error("settings.json to a server", error: error)
        }
        await installClaudeAndGoOn()
    }

    /// Gives the server its proxy, installs Claude Code through it, and goes on to the sign-in and git once it is in.
    private func installClaudeAndGoOn() async {
        // The download of Claude Code and the sign-in go through the server's proxy.
        await mac.giveProxy(delegate?.currentName(of: self) ?? server.target.name, remote.client)
        guard await installClaude() else { return }
        delegate?.agentInstalled(by: self)
        await lookAtSignIn()
        await prepareGit()
    }

    /// Installs Claude Code again after the server's proxy changed, when its install failed to download.
    ///
    /// The proxy is what likely failed it. Nothing while an install runs or once it went.
    package func proxyChanged() {
        guard installing == nil, claudeDownloadFailed else { return }
        installing = Task {
            await installClaudeAndGoOn()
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

    /// Installs this Mac's Claude Code version on the server, unless it has it.
    ///
    /// - Returns: Whether the server has it now.
    private func installClaude() async -> Bool {
        claudeDownloadFailed = false
        set(.claude, .running(0))
        if let wanted = mac.claudeVersion, let current = try? await claude.status().current, current >= wanted {
            set(.claude, .done, detail: "already there")
            return true
        }
        for await line in claude.install(mac.claudeVersion) {
            switch line {
            case .downloading(let version, let received, let total):
                installItems[Item.claude.rawValue].title = "Install Claude Code \(version)"
                set(.claude, .running(total > 0 ? Double(received) / Double(total) : 0))
            case .installed(let version):
                installItems[Item.claude.rawValue].title = "Install Claude Code \(version)"
                set(.claude, .done)
                return true
            case .failed(let failure):
                if case .downloadFailed = failure {
                    claudeDownloadFailed = true
                }
                set(.claude, .failed(ErrorText.of(failure)))
                return false
            }
        }
        set(.claude, .interrupted("connection lost"))
        return false
    }

    private func set(_ item: Item, _ progress: InstallItem.Progress, detail: String? = nil) {
        guard installItems.indices.contains(item.rawValue) else { return }
        installItems[item.rawValue].progress = progress
        if let detail { installItems[item.rawValue].detail = detail }
    }

    // MARK: - Sign-in

    /// Shows the sign-in the server has; without one, asks the account's page ahead.
    private func lookAtSignIn() async {
        if let status = try? await claude.authStatus(), status.signedIn {
            model?.signedIn = Self.signedIn(status)
        } else if model?.method == .account {
            startLogin()
        }
    }

    package func prepareSignIn(_ method: ClaudeSignInMethod?) {
        if method == .account { startLogin() } else { stopLogin() }
    }

    package func signIn(_ method: ClaudeSignInMethod, secret: String) {
        Task {
            do {
                switch method {
                case .account:
                    guard let login else {
                        startLogin()
                        model?.signInFailed(ClaudeSetupFailure.noSignIn.sentence)
                        return
                    }
                    // The login's lines tell the end.
                    try await claude.submit(secret, to: login.id)
                case .token:
                    try await claude.setToken(.oauthToken, secret)
                    await tookSignIn(.token)
                case .apiKey:
                    try await claude.setToken(.apiKey, secret)
                    await tookSignIn(.apiKey)
                }
            } catch {
                model?.signInFailed(ErrorText.of(error))
            }
        }
    }

    private func startLogin() {
        guard login == nil, model?.signedIn == nil || model?.choosesSignIn == true else { return }
        let (id, lines) = claude.login()
        let task = Task { [weak self] in
            for await line in lines {
                switch line {
                case .signInPage(let page): self?.model?.signInURL = page
                case .waitingForCode: break
                case .signedIn: await self?.tookSignIn(.account)
                case .failed(let failure): self?.model?.signInFailed(ErrorText.of(failure))
                }
            }
            if self?.login?.id == id { self?.login = nil }
        }
        login = (id, task)
    }

    private func stopLogin() {
        login?.task.cancel()
        login = nil
        model?.signInURL = nil
    }

    private func tookSignIn(_ method: ClaudeSignInMethod) async {
        guard let status = try? await claude.authStatus(), status.signedIn else {
            model?.signInFailed("Claude Code on \(server.target.name) is still not signed in.")
            return
        }
        delegate?.setter(self, signedIn: method, at: Date())
        model?.signedIn(Self.signedIn(status))
    }

    static func signedIn(_ status: ClaudeAuthStatus) -> ClaudeSignedIn {
        let method = MachineState.method(of: status.method) ?? .account
        return ClaudeSignedIn(account: status.email ?? method.title, method: method)
    }

    // MARK: - Sync

    package func keepSync(instructions: Bool, connections: Bool) {
        delegate?.setter(self, keptSync: instructions, connections: connections)
        guard instructions else { return }
        Task {
            do {
                try await syncInstructions()
            } catch {
                Self.log.error("instructions to a server", error: error)
            }
        }
    }

    /// Makes the server's instructions this Mac's: the bytes go only for what the server lacks.
    private func syncInstructions() async throws {
        let files = try await mac.instructions()
        let have = try await claude.instructions().files
        var sent = files.map { file in
            var file = file
            if have[file.path] == file.sha256 { file.content = nil }
            return file
        }
        let result = try await claude.syncInstructions(sent)
        guard !result.missing.isEmpty else { return }
        let missing = Set(result.missing)
        sent = files.map { file in
            var file = file
            if !missing.contains(file.path), have[file.path] == file.sha256 { file.content = nil }
            return file
        }
        _ = try await claude.syncInstructions(sent)
    }

    /// Gives the server what of this Mac's `settings.json` a server takes: the rest never leaves the Mac.
    private func syncSettings() async throws {
        guard let settings = try await mac.settings() else { return }
        let carried = ClaudeSettingsTransfer.carried(from: settings.objectValue ?? [:])
        let refused = try await claude.syncSettings(.object(carried.settings)).skipped
        let kept = Set(carried.skipped.map(\.key))
        settingsLeft = carried.skipped + refused.filter { !kept.contains($0.key) }
        guard !settingsLeft.isEmpty else { return }
        Self.log.notice(
            "settings.json: \(settingsLeft.count) keys stayed on the Mac",
            detail: settingsLeft.map { "\($0.key) (\($0.reason.rawValue))" }.joined(separator: ", ")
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
        if step > .install, !isInstalling {
            let claudeVersion = try? await claude.status().current
            installItems = [
                InstallItem("Install Drakkar on the server", detail: build, progress: .done),
                InstallItem(
                    "Start Drakkar on the server",
                    detail: server.check.systemd ? "keeps running after you log out" : "until the server restarts",
                    progress: .done
                ),
                InstallItem(
                    "Install Claude Code \(claudeVersion.map(String.init(describing:)) ?? "")",
                    progress: .done
                ),
            ]
        }
        if step > .signIn, let status = try? await claude.authStatus(), status.signedIn {
            model?.signedIn = Self.signedIn(status)
        }
        // A setup taken up before Git access still reaches it: its key is there to show once the sign-in is done.
        if step >= .signIn { await prepareGit() }
        model?.resume(at: step)
    }

    /// Opens the card of `task` of a server set up before, as a link of its page does: Git access shows the server's
    /// key, made when it has none, Commits as the name and email the server's git has, Claude sign-in the sign-in
    /// found.
    func openCard(_ task: SetupTask) async {
        replacesIdentity = true
        switch task {
        case .gitAccess:
            await prepareGit()
        case .commits:
            await prepareGit(makingKey: false)
        case .signIn:
            if let status = try? await claude.authStatus(), status.signedIn { model?.signedIn = Self.signedIn(status) }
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
        // `claude auth login` on the server waits for its code with no end of its own.
        stopLogin()
    }

    /// Cancel setup: the install under way stops, and so does a sign-in waiting for its code.
    ///
    /// - Returns: Whether the server has nothing of Drakkar: no install ran from the card, and its first look found no
    ///   host there.
    func stop() -> Bool {
        let installed = installing != nil || !installItems.isEmpty
        installing?.cancel()
        stopLogin()
        return !installed && server.check.installedBuilds.isEmpty
    }

    private static func lastLines(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")
    }
}
