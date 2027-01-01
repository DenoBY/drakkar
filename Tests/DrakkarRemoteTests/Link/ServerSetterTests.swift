import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarMachineLink

/// The setup of a server over a fake ssh and a host in memory that answers `agentSetup.*` and `gitAccess.*`.
@MainActor
@Suite(.hangGuard)
struct ServerSetterTests {
    let host = ScriptedHost()
    let session: FakeSession
    let installer: CheckingInstaller
    let remote: RemoteHostClient

    nonisolated static let instructions = [
        AgentInstructionFile(path: "CLAUDE.md", sha256: "new", executable: false, content: Data("Be brief.".utf8)),
        AgentInstructionFile(path: "agents/a.md", sha256: "same", executable: false, content: Data("a".utf8)),
    ]

    init() async throws {
        var check = ServerCheck.ready
        check.cLibrary = .glibc
        check.systemName = "Ubuntu 24.04.1 LTS"
        check.user = "deploy"
        check.systemd = true
        session = FakeSession(prompts: { _ in .cancel }, check: check, host: host)
        installer = CheckingInstaller(session: session)
        var configuration = RemoteHostClient.Configuration()
        configuration.backoff = Backoff(first: .milliseconds(10))
        remote = RemoteHostClient(
            client: HostClient(
                identity: HostClient.Identity(
                    build: "100",
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                )
            ),
            link: session,
            systemEvents: TestSystemEvents(),
            configuration: configuration
        )
        let version = try #require(AgentVersion("2.1.90"))
        try await host.answer("agentSetup.status", with: AgentSetupStatus(installed: [version]))
        try await host.answer(
            "agentSetup.auth.status",
            with: AgentAuthStatus(method: .none, signedIn: false),
            AgentAuthStatus(method: .oauthToken, signedIn: true)
        )
        try await host.answer("agentSetup.auth.setToken", with: Empty())
        try await host.answer(
            "agentSetup.instructions.list",
            with: AgentInstructionsList(files: ["agents/a.md": "same"])
        )
        try await host.answer(
            "agentSetup.instructions.sync",
            with: AgentInstructionsSyncResult(written: 1, removed: 0, missing: [], refused: [])
        )
        try await host.answer("agentSetup.settings.sync", with: AgentSettingsSyncResult(skipped: []))
        try await host.answer("agentSetup.proxy.set", with: Empty())
        try await host.answer(
            "gitAccess.status",
            with: GitAccessStatus(key: nil, identity: GitIdentity(name: nil, email: "srv@example.com"), remote: nil),
            GitAccessStatus(key: nil, identity: GitIdentity(name: nil, email: nil), remote: .reachable)
        )
        try await host.answer("gitAccess.createKey", with: GitAccessKey(publicKey: "ssh-ed25519 AAAAsrv drakkar@dev-4"))
        try await host.answer("gitAccess.identity.set", with: GitIdentity(name: "Me", email: "srv@example.com"))
        try await host.answer("gitAccess.hosting.check", with: GitRemoteAccess.reachable)
    }

    nonisolated static let claude = MacAgent(
        version: AgentVersion("2.1.90"),
        instructions: { Self.instructions },
        settings: {
            let carried = ClaudeSettingsTransfer.carried(from: ["model": .string("opus"), "hooks": .object([:])])
            return MacAgent.Settings(carried: .object(carried.settings), left: carried.skipped)
        }
    )
    nonisolated static let codex = MacAgent(version: AgentVersion("0.180.0"), instructions: { [] })

    func setter(
        agents: [AgentKind: MacAgent] = [.claude: Self.claude],
        delegate: (any ServerSetterDelegate)? = nil
    ) throws -> ServerSetter {
        let server = ConnectedServer(
            target: ConnectTarget(name: "dev-4", address: "deploy@dev-4", configHost: "dev-4"),
            session: session,
            check: ServerCheck.ready,
            keyFile: nil
        )
        let mac = MacSide(
            agents: agents,
            giveProxy: { name, client in
                let proxy =
                    name == "dev-4" ? AgentProxy(address: "http://proxy.example:3128", user: "u", password: "p") : nil
                try? await HostAgentSetupClient(client: client, kind: .claude).setProxy(proxy)
            },
            origins: [
                ProjectOrigin(project: "a", origin: "git@github.com:me/a.git"),
                ProjectOrigin(project: "b", origin: "https://github.com/me/b"),
                ProjectOrigin(project: "c", origin: "ssh://git@git.home.lan:2222/me/c"),
                // A folder of several repositories brings each repository's origin under its own name.
                ProjectOrigin(project: "shop", origin: "git@bitbucket.org:team/shop-back.git"),
                ProjectOrigin(project: "shop", origin: "git@bitbucket.org:team/shop-front.git"),
            ],
            commitName: "Me",
            commitEmail: "me@mac.example.com"
        )
        return ServerSetter(
            server: server,
            remote: remote,
            installer: installer,
            build: "100",
            mac: mac,
            delegate: delegate
        )
    }

    @Test func installsSignsInSyncsAndSetsGitUp() async throws {
        let told = SetupTold()
        let setter = try setter(delegate: told)
        let model = setter.makeModel()
        // Only the hostings the projects are on, a project once on each; gitlab.com with none is not listed.
        #expect(model.hostings.map(\.host) == ["github.com", "git.home.lan:2222", "bitbucket.org"])
        #expect(model.hostings.map(\.projects) == [["a", "b"], ["c"], ["shop"]])
        #expect(model.hostings.first?.keysPage == "https://github.com/settings/keys")

        model.confirm()
        #expect(await eventually { model.isInstalled })
        #expect(
            model.installItems.map(\.title) == [
                "Install Drakkar on the server", "Start Drakkar on the server", "Install Claude Code 2.1.90",
            ]
        )
        #expect(model.installItems.map(\.detail) == ["100", "until the server restarts", "already there"])
        #expect(await installer.installs == 1)
        #expect(await eventually { model.serverKey == "ssh-ed25519 AAAAsrv drakkar@dev-4" })
        #expect(model.commitName == "Me" && model.commitEmail == "srv@example.com")
        // The server's proxy goes before Claude Code: the download goes through it.
        let order = await host.calls.map(\.method)
            .filter { ["agentSetup.settings.sync", "agentSetup.proxy.set", "agentSetup.status"].contains($0) }
        #expect(order == ["agentSetup.settings.sync", "agentSetup.proxy.set", "agentSetup.status"])
        let proxy = try #require(await host.params(of: "agentSetup.proxy.set").first ?? nil)
        #expect(
            proxy.objectValue?["proxySet"]?.objectValue?["proxy"]?.objectValue?["address"]
                == .string("http://proxy.example:3128")
        )
        let settings = try #require(await host.params(of: "agentSetup.settings.sync").first ?? nil)
        #expect(settings.objectValue?["settingsSync"]?.objectValue?["settings"] == .object(["model": .string("opus")]))

        model.confirm()
        #expect(model.step == .signIn(.claude))
        let signIn = try #require(model.signIn(of: .claude))
        signIn.method = .token
        signIn.secret = "sk-ant-oat01-x"
        model.syncConnections = false
        model.confirm()
        #expect(await eventually { model.step == .git })
        #expect(signIn.signedIn == AgentSignedIn(account: "Token from this Mac", method: .token))
        #expect(told.signedIn == [.claude: .token])
        #expect(told.kept == [.claude: [true, false]])
        let token = try #require(await host.params(of: "agentSetup.auth.setToken").first ?? nil)
        #expect(token.objectValue?["authSetToken"]?.objectValue?["value"] == .string("sk-ant-oat01-x"))
        #expect(await eventually { await !host.params(of: "agentSetup.instructions.sync").isEmpty })
        let synced = try #require(await host.params(of: "agentSetup.instructions.sync").first ?? nil)
        let files = try #require(synced.objectValue?["instructionsSync"]?.objectValue?["files"]?.arrayValue)
        // The bytes go only where the server's hash differs.
        #expect(files.map { $0.objectValue?["content"] != nil } == [true, false])

        model.checkAccess("github.com")
        #expect(await eventually { model.hostings.first?.access == .fetchAndPush })
        let checked = await host.params(of: "gitAccess.status").last ?? nil
        #expect(checked?.objectValue?["status"]?.objectValue?["remote"] == .string("git@github.com:me/a.git"))
        #expect(await host.params(of: "gitAccess.hosting.check").isEmpty)
        // A common hosting that refuses the repository asked still tells by its ssh greeting that it took the key.
        try await host.answer(
            "gitAccess.status",
            with: GitAccessStatus(
                key: nil,
                identity: GitIdentity(name: nil, email: nil),
                remote: .denied(message: "Repository not found.")
            )
        )
        model.checkAccess("bitbucket.org")
        #expect(await eventually { model.hostings[2].access == .keyAccepted })
        let asked = await host.params(of: "gitAccess.status").last ?? nil
        #expect(
            asked?.objectValue?["status"]?.objectValue?["remote"] == .string("git@bitbucket.org:team/shop-back.git")
        )
        let greeted = await host.params(of: "gitAccess.hosting.check").last ?? nil
        #expect(greeted?.objectValue?["hostingCheck"]?.objectValue?["host"] == .string("bitbucket.org"))
        // A hosting of one's own has no greeting to ask: its refusal stands.
        model.checkAccess("git.home.lan:2222")
        #expect(await eventually { model.hostings[1].access == .denied("Repository not found.") })
        #expect(await host.params(of: "gitAccess.hosting.check").count == 1)
        model.confirm()
        #expect(await eventually { await !host.params(of: "gitAccess.identity.set").isEmpty })
        #expect(model.step == .project)
        await remote.stop()
    }

    @Test("The keys of settings.json that stayed on the Mac, its own and those the host left, are kept by name")
    func keepsTheSettingsLeftOnTheMac() async throws {
        try await host.answer(
            "agentSetup.settings.sync",
            with: AgentSettingsSyncResult(skipped: [
                AgentSettingsSkip(key: "hooks", reason: .macProgram),
                AgentSettingsSkip(key: "model", reason: .macOnly),
            ])
        )
        let setter = try setter()
        let model = setter.makeModel()
        model.confirm()
        #expect(await eventually { model.isInstalled })
        #expect(
            setter.settingsLeft == [
                .claude: [
                    AgentSettingsSkip(key: "hooks", reason: .macProgram),
                    AgentSettingsSkip(key: "model", reason: .macOnly),
                ]
            ]
        )
        await remote.stop()
    }

    /// The agents the calls of `method` were for, in order.
    private func agents(of method: String) async -> [String?] {
        await host.params(of: method).map { $0?.objectValue?["agent"]?.stringValue }
    }

    /// The host has neither agent, and none is signed in.
    private func lacksBothAgents() async throws {
        for agent in [AgentKind.claude, .codex] {
            try await host.answer("agentSetup.status", for: agent, with: AgentSetupStatus(installed: []))
            try await host.answer(
                "agentSetup.auth.status",
                for: agent,
                with: AgentAuthStatus(method: .none, signedIn: false)
            )
        }
    }

    @Test("Both agents of this Mac are installed, each in its version and with a sign-in of its own")
    func installsBothAgents() async throws {
        try await lacksBothAgents()
        let claude = try #require(AgentVersion("2.1.90"))
        let codex = try #require(AgentVersion("0.180.0"))
        try await host.stream("agentSetup.install", for: .claude, [AgentInstallLine.installed(claude)])
        try await host.stream(
            "agentSetup.install",
            for: .codex,
            [AgentInstallLine.downloading(version: codex, received: 1, total: 0), .installed(codex)]
        )
        let told = SetupTold()
        let setter = try setter(agents: [.claude: Self.claude, .codex: Self.codex], delegate: told)
        let model = setter.makeModel()
        #expect(model.offeredAgents == [.claude, .codex])
        model.confirm()
        #expect(await eventually { model.isInstalled })
        #expect(told.put == [.claude, .codex])
        #expect(
            model.installItems.map(\.title) == [
                "Install Drakkar on the server", "Start Drakkar on the server", "Install Claude Code 2.1.90",
                "Install Codex 0.180.0",
            ]
        )
        #expect(model.installItems.map(\.progress) == [.done, .done, .done, .done])
        #expect(await agents(of: "agentSetup.install") == ["claude", "codex"])
        // Codex's settings stay on the Mac.
        #expect(await agents(of: "agentSetup.settings.sync") == ["claude"])
        #expect(
            model.steps == [.requirements, .install, .signIn(.claude), .signIn(.codex), .git, .project, .done]
        )
        await remote.stop()
    }

    @Test("A download that fails for one agent leaves the other installed, and goes again alone with a new proxy")
    func aFailedDownloadOfOneAgentDoesNotHoldTheOther() async throws {
        try await lacksBothAgents()
        let claude = try #require(AgentVersion("2.1.90"))
        let codex = try #require(AgentVersion("0.180.0"))
        try await host.stream(
            "agentSetup.install",
            for: .claude,
            [AgentInstallLine.failed(.downloadFailed("curl: (7) no route"))]
        )
        try await host.stream("agentSetup.install", for: .codex, [AgentInstallLine.installed(codex)])
        let setter = try setter(agents: [.claude: Self.claude, .codex: Self.codex])
        let model = setter.makeModel()
        model.confirm()
        #expect(await eventually { model.isInstalled })
        #expect(
            model.installItems.map(\.progress)
                == [.done, .done, .failed("The download failed: curl: (7) no route"), .done]
        )
        #expect(model.installItems.map(\.downloadFailed) == [false, false, true, false])
        #expect(model.steps == [.requirements, .install, .signIn(.codex), .git, .project, .done])

        #expect(await eventually { !setter.isInstalling })
        try await host.stream("agentSetup.install", for: .claude, [AgentInstallLine.installed(claude)])
        setter.proxyChanged()
        #expect(await eventually { model.installItems.allSatisfy { $0.progress == .done } })
        #expect(await agents(of: "agentSetup.install") == ["claude", "codex", "claude"])
        #expect(model.steps.contains(.signIn(.claude)))
        await remote.stop()
    }

    private struct CodexSignIn {
        let setter: ServerSetter
        let model: MachineSetupModel
        let signIn: AgentSignInModel
    }

    /// The setup of a server that has Codex, at its sign-in.
    private func codexSignIn(delegate: (any ServerSetterDelegate)? = nil) async throws -> CodexSignIn {
        let version = try #require(AgentVersion("0.180.0"))
        try await host.answer("agentSetup.status", for: .codex, with: AgentSetupStatus(installed: [version]))
        try await host.answer(
            "agentSetup.auth.status",
            for: .codex,
            with: AgentAuthStatus(method: .none, signedIn: false),
            AgentAuthStatus(method: .account, signedIn: true, email: "me@example.com")
        )
        let setter = try setter(agents: [.codex: Self.codex], delegate: delegate)
        let model = setter.makeModel()
        model.confirm()
        // The look at its sign-in is over once the install is: the next one finds it signed in.
        #expect(await eventually { model.isInstalled && !setter.isInstalling })
        model.confirm()
        #expect(model.step == .signIn(.codex))
        return CodexSignIn(setter: setter, model: model, signIn: try #require(model.signIn(of: .codex)))
    }

    @Test("OpenAI's refusal of the server reaches the sign-in as one of the server, not of the account")
    func aRefusalByTheMakerIsOfTheServer() async throws {
        try await host.stream(
            "agentSetup.auth.login",
            for: .codex,
            [AgentLoginLine.failed(.refusedByMaker(status: 403))]
        )
        let codex = try await codexSignIn()
        let (setter, model, signIn) = (codex.setter, codex.model, codex.signIn)
        #expect(await eventually { signIn.failure == .refusedServer("OpenAI refused this server (403)") })
        #expect(signIn.isRefused && signIn.signedIn == nil && signIn.code == nil)
        #expect(model.step == .signIn(.codex))
        setter.close()
        await remote.stop()
    }

    @Test("A sign-in the server had already is told with its way, so the machine list knows the agent is signed in")
    func aSignInFoundIsTold() async throws {
        let version = try #require(AgentVersion("0.180.0"))
        try await host.answer("agentSetup.status", for: .codex, with: AgentSetupStatus(installed: [version]))
        try await host.answer(
            "agentSetup.auth.status",
            for: .codex,
            with: AgentAuthStatus(method: .apiKey, signedIn: true)
        )
        let told = SetupTold()
        let setter = try setter(agents: [.codex: Self.codex], delegate: told)
        let model = setter.makeModel()
        model.confirm()
        #expect(await eventually { model.isInstalled && !setter.isInstalling })
        #expect(told.found == [.codex: .apiKey])
        #expect(told.signedIn.isEmpty)
        #expect(model.signIn(of: .codex)?.signedIn?.method == .apiKey)
        setter.close()
        await remote.stop()
    }

    @Test("Continue of Install waits until the server tells who is signed in there, but not for ever")
    func continueWaitsForWhoIsSignedIn() async throws {
        for answersInTime in [true, false] {
            let answers = Latch()
            await host.hold("agentSetup.auth.status", until: answers)
            try await host.answer(
                "agentSetup.auth.status",
                with: AgentAuthStatus(method: .oauthToken, signedIn: true)
            )
            let told = SetupTold()
            let setter = try setter(delegate: told)
            if !answersInTime { setter.signInLookLimit = .milliseconds(50) }
            let model = setter.makeModel()
            model.confirm()
            #expect(await eventually { model.isInstalled })
            if answersInTime {
                #expect(!model.canConfirm)
                #expect(setter.makeModel().isLookingAtSignIns)
                setter.model = model
                answers.open()
                #expect(await eventually { model.canConfirm })
                model.confirm()
                #expect(model.step == .signIn(.claude) && model.shownSignIn?.choosesWay == false)
            } else {
                #expect(await eventually { model.canConfirm })
                model.confirm()
                #expect(model.step == .signIn(.claude) && model.shownSignIn?.choosesWay == true)
                answers.open()
                #expect(await eventually { model.shownSignIn?.choosesWay == false })
            }
            #expect(told.kept.isEmpty && model.step == .signIn(.claude))
            setter.close()
        }
        await remote.stop()
    }

    @Test("The code of an account shows, and once it is entered the sign-in counts with nothing more to click")
    func aCodeEnteredSignsInByItself() async throws {
        let entered = Latch()
        let page = "https://auth.openai.com/codex/device"
        let expiresAt = Date(timeIntervalSince1970: 1_800_000_000)
        try await host.stream(
            "agentSetup.auth.login",
            for: .codex,
            [AgentLoginLine.enterCode("WXYZ-12345", page: page, expiresAt: expiresAt)],
            then: entered,
            [.signedIn]
        )
        let told = SetupTold()
        let codex = try await codexSignIn(delegate: told)
        let (setter, model, signIn) = (codex.setter, codex.model, codex.signIn)
        #expect(await eventually { signIn.code != nil })
        #expect(signIn.code == AgentSignInCode("WXYZ-12345", page: page, expiresAt: expiresAt))
        #expect(signIn.signedIn == nil && told.signedIn.isEmpty)

        entered.open()
        #expect(await eventually { model.step == .git })
        #expect(signIn.signedIn == AgentSignedIn(account: "me@example.com", method: .account))
        #expect(signIn.code == nil)
        #expect(told.signedIn == [.codex: .account])
        #expect(told.kept[.codex] != nil)
        #expect(await host.params(of: "agentSetup.auth.submitCode").isEmpty)
        setter.close()
        await remote.stop()
    }

    @Test("Continue setup at the sign-in shows the server's key at Git access, as the first run does")
    func resumeAtSignInShowsTheKey() async throws {
        let setter = try setter()
        let model = setter.makeModel()
        model.confirm()
        #expect(await eventually { model.serverKey == "ssh-ed25519 AAAAsrv drakkar@dev-4" })
        model.serverKey = ""
        await setter.resume(at: .signIn(.claude))
        #expect(model.step == .signIn(.claude))
        #expect(model.serverKey == "ssh-ed25519 AAAAsrv drakkar@dev-4")
    }

    @Test func aFixRunsAtOnceWhereSudoAsksNoPassword() async throws {
        var check = ServerCheck.ready
        check.cLibrary = .glibc
        check.user = "root"
        check.systemd = true
        let setter = ServerSetter(
            server: ServerConnectorTests.ConnectedFixture(check: check).server(session: session),
            remote: remote,
            installer: installer,
            build: "100",
            mac: MacSide(agents: [:]),
            delegate: nil
        )
        let model = setter.makeModel()
        // `sudo -n true` passes, as for root: no password is asked, the fix runs with none.
        model.askToFix(.linger)
        #expect(await eventually { model.requirements.first { $0.kind == .linger }?.fix == .fixed })
        let runs = await session.runs
        #expect(runs.first?.command == RemoteCommand(["sudo", "-n", "true"]))
        #expect(runs.last?.input == Array("\n".utf8))
    }

    @Test func aFixRunsWithSudoAndItsPasswordOnce() async throws {
        var check = ServerCheck.ready
        check.cLibrary = .glibc
        check.user = "deploy"
        check.systemd = true
        let lingering = ServerConnectorTests.ConnectedFixture(check: check)
        let setter = ServerSetter(
            server: lingering.server(session: session),
            remote: remote,
            installer: installer,
            build: "100",
            mac: MacSide(agents: [:]),
            delegate: nil
        )
        let model = setter.makeModel()
        #expect(model.requirements.map(\.kind) == [.system, .disk, .memory, .tools, .linger])
        let linger = try #require(model.requirements.first { $0.kind == .linger })
        #expect(linger.command == "sudo loginctl enable-linger deploy")
        // `sudo -n true` fails: sudo asks a password here, so the card asks for it.
        await session.setCommandStatus(1)
        model.askToFix(.linger)
        #expect(await eventually { model.requirements.first { $0.kind == .linger }?.fix == .password })
        await session.setCommandStatus(0)
        model.sudoPassword = "pw"
        model.runFix(.linger)
        #expect(await eventually { model.requirements.first { $0.kind == .linger }?.fix == .fixed })
        let run = try #require(await session.runs.last)
        // The user the server named is only shown: `$SUDO_USER` runs.
        #expect(run.command == FixCommand.linger(shownAs: "deploy").run)
        #expect(!run.command.line.contains("deploy") && run.command.line.contains("$SUDO_USER"))
        #expect(run.input == Array("pw\n".utf8))

        await session.setCommandStatus(1)
        model.askToFix(.linger)
        #expect(await eventually { model.requirements.first { $0.kind == .linger }?.fix == .password })
        model.sudoPassword = "wrong"
        model.runFix(.linger)
        #expect(
            await eventually {
                model.requirements.first { $0.kind == .linger }?.fix == .failed("sudo: 1 incorrect password")
            }
        )
    }
}

extension ServerConnectorTests {
    /// A server Connect a server reached, with the check a test gives.
    struct ConnectedFixture {
        var check: ServerCheck

        @MainActor func server(session: FakeSession) -> ConnectedServer {
            ConnectedServer(
                target: ConnectTarget(name: "dev-4", address: "deploy@dev-4"),
                session: session,
                check: check,
                keyFile: nil
            )
        }
    }
}

/// What a setup told the machine list of its sign-in and consents.
@MainActor
private final class SetupTold: ServerSetterDelegate {
    private(set) var put: [AgentKind] = []
    private(set) var signedIn: [AgentKind: AgentSignInMethod] = [:]
    private(set) var found: [AgentKind: AgentSignInMethod] = [:]
    /// Of each agent: whether its instructions sync, and whether the connections do.
    private(set) var kept: [AgentKind: [Bool]] = [:]

    func currentName(of setter: ServerSetter) -> String? { nil }

    func setter(_ setter: ServerSetter, puts agents: [AgentKind]) {
        put = agents
    }

    func setter(_ setter: ServerSetter, signedIn agent: AgentKind, _ method: AgentSignInMethod, at date: Date) {
        signedIn[agent] = method
    }

    func setter(_ setter: ServerSetter, found method: AgentSignInMethod, signInOf agent: AgentKind) {
        found[agent] = method
    }

    func setter(
        _ setter: ServerSetter,
        keptSyncOf agent: AgentKind,
        instructions: Bool,
        connections: Bool
    ) {
        kept[agent] = [instructions, connections]
    }

    func setter(_ setter: ServerSetter, addsProject project: String) {}
    func agentInstalled(by setter: ServerSetter) {}
    func setter(_ setter: ServerSetter, checked access: GitHosting.Access, of hosting: String) {}
    func setter(_ setter: ServerSetter, setIdentity identity: GitIdentity) {}
}
