import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

/// The setup of a server over a fake ssh and a host in memory that answers `agentSetup.*` and `gitAccess.*`.
@MainActor
@Suite(.hangGuard)
struct ServerSetterTests {
    let host = ScriptedHost()
    let session: FakeSession
    let installer: CheckingInstaller
    let remote: RemoteHostClient

    nonisolated static let instructions = [
        ClaudeInstructionFile(path: "CLAUDE.md", sha256: "new", executable: false, content: Data("Be brief.".utf8)),
        ClaudeInstructionFile(path: "agents/a.md", sha256: "same", executable: false, content: Data("a".utf8)),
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
        let version = try #require(ClaudeVersion("2.1.90"))
        try await host.answer("agentSetup.status", with: ClaudeSetupStatus(installed: [version]))
        try await host.answer(
            "agentSetup.auth.status",
            with: ClaudeAuthStatus(method: .none, signedIn: false),
            ClaudeAuthStatus(method: .oauthToken, signedIn: true)
        )
        try await host.answer("agentSetup.auth.setToken", with: Empty())
        try await host.answer(
            "agentSetup.instructions.list",
            with: ClaudeInstructionsList(files: ["agents/a.md": "same"])
        )
        try await host.answer(
            "agentSetup.instructions.sync",
            with: ClaudeInstructionsSyncResult(written: 1, removed: 0, missing: [], refused: [])
        )
        try await host.answer("agentSetup.settings.sync", with: ClaudeSettingsSyncResult(skipped: []))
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

    func setter(delegate: (any ServerSetterDelegate)? = nil) throws -> ServerSetter {
        let server = ConnectedServer(
            target: ConnectTarget(name: "dev-4", address: "deploy@dev-4", configHost: "dev-4"),
            session: session,
            check: ServerCheck.ready,
            keyFile: nil
        )
        let mac = MacSide(
            claudeVersion: ClaudeVersion("2.1.90"),
            instructions: { Self.instructions },
            settings: { .object(["model": .string("opus"), "hooks": .object([:])]) },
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
        #expect(model.step == .signIn)
        model.method = .token
        model.signInSecret = "sk-ant-oat01-x"
        model.syncConnections = false
        model.confirm()
        #expect(await eventually { model.step == .git })
        #expect(model.signedIn == ClaudeSignedIn(account: "Token from this Mac", method: .token))
        #expect(told.signedIn == .token)
        #expect(told.kept.map { [$0.0, $0.1] } == [true, false])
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
            with: ClaudeSettingsSyncResult(skipped: [
                ClaudeSettingsSkip(key: "hooks", reason: .macProgram),
                ClaudeSettingsSkip(key: "model", reason: .macOnly),
            ])
        )
        let setter = try setter()
        let model = setter.makeModel()
        model.confirm()
        #expect(await eventually { model.isInstalled })
        #expect(
            setter.settingsLeft == [
                ClaudeSettingsSkip(key: "hooks", reason: .macProgram),
                ClaudeSettingsSkip(key: "model", reason: .macOnly),
            ]
        )
        await remote.stop()
    }

    @Test("Continue setup at the sign-in shows the server's key at Git access, as the first run does")
    func resumeAtSignInShowsTheKey() async throws {
        let setter = try setter()
        let model = setter.makeModel()
        model.confirm()
        #expect(await eventually { model.serverKey == "ssh-ed25519 AAAAsrv drakkar@dev-4" })
        model.serverKey = ""
        await setter.resume(at: .signIn)
        #expect(model.step == .signIn)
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
            mac: MacSide(claudeVersion: nil, instructions: { [] }, settings: { nil }),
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
            mac: MacSide(claudeVersion: nil, instructions: { [] }, settings: { nil }),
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
    private(set) var signedIn: ClaudeSignInMethod?
    private(set) var kept: (Bool, Bool)?

    func currentName(of setter: ServerSetter) -> String? { nil }

    func setter(_ setter: ServerSetter, signedIn method: ClaudeSignInMethod, at date: Date) {
        signedIn = method
    }

    func setter(_ setter: ServerSetter, keptSync instructions: Bool, connections: Bool) {
        kept = (instructions, connections)
    }

    func setter(_ setter: ServerSetter, addsProject project: String) {}
    func agentInstalled(by setter: ServerSetter) {}
    func setter(_ setter: ServerSetter, checked access: GitHosting.Access, of hosting: String) {}
    func setter(_ setter: ServerSetter, setIdentity identity: GitIdentity) {}
}
