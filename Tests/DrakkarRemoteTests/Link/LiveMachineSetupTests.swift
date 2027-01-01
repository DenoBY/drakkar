import CryptoKit
import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarRemote

/// Connect a server and its setup against a real server, by hand only, in a home of its own there.
///
/// - `DRAKKAR_LIVE_SETUP_SERVER`: `user@host:port` of the server; ssh trusts its host key through the card and keeps
///   it nowhere (`UserKnownHostsFile /dev/null`).
/// - `DRAKKAR_LIVE_SETUP_HOME`: a folder on the server that is the home of every command and of the host, so the
///   user's own `~/.drakkar-host`, `~/.claude` and sign-in there stay untouched.
/// - `DRAKKAR_LIVE_SETUP_BINARIES`, `DRAKKAR_LIVE_SETUP_BUILD`: the folder of `drakkar-host-<arch>` and its build.
/// - `DRAKKAR_LIVE_SETUP_CLAUDE`: the Claude Code version to install, this Mac's.
///
/// The download goes through the proxy of this Mac's `~/.claude/settings.json`, as the setup sends it, or of the file
/// `DRAKKAR_LIVE_SETUP_SETTINGS` names in its place.
@MainActor
@Suite(
    "Machine setup on a live server",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_SETUP_SERVER"] != nil)
)
struct LiveMachineSetupTests {
    let environment = ProcessInfo.processInfo.environment

    /// A server's ssh whose commands and host run in another home.
    actor HomeSession: DrakkarMachineLink.ServerSession {
        let ssh: SSHConnection
        let home: String

        init(ssh: SSHConnection, home: String) {
            self.ssh = ssh
            self.home = home
        }

        static func inHome(_ home: String, _ command: RemoteCommand) -> RemoteCommand {
            RemoteCommand([
                "env", "HOME=\(home)", "XDG_RUNTIME_DIR=\(home)/run", "DBUS_SESSION_BUS_ADDRESS=unix:path=\(home)/none",
                "/bin/sh", "-c", command.line,
            ])
        }

        func ensureSignedIn() async throws(SSHFailure) { try await ssh.ensureSignedIn() }

        func run(_ command: RemoteCommand, input: [UInt8], limit: Duration?) async throws(SSHFailure) -> RemoteRun {
            try await ssh.run(Self.inHome(home, command), input: input, limit: limit)
        }

        func open(interactive: Bool) async throws(SSHFailure) -> any HostTransport {
            try await ssh.open(interactive: interactive)
        }

        func ended(_ transport: any HostTransport) async -> SSHFailure? { await ssh.ended(transport) }
        func isHealthy() async -> Bool { await ssh.isHealthy() }
        func giveUpSilentControl(unless answers: @Sendable () async -> Bool) async -> Bool {
            await ssh.giveUpSilentControl(unless: answers)
        }
        func close() async { await ssh.close() }
    }

    @Test(HangGuard(looks: 3000))
    func connectInstallPrepareTheSignInAndGit() async throws {
        let server = try SSHTarget(address: try #require(environment["DRAKKAR_LIVE_SETUP_SERVER"]))
        let home = try #require(environment["DRAKKAR_LIVE_SETUP_HOME"])
        let build = try #require(environment["DRAKKAR_LIVE_SETUP_BUILD"])
        let binaries = HostBinaries(folder: try #require(environment["DRAKKAR_LIVE_SETUP_BINARIES"]), build: build)
        let folder = try ShortDirectory()
        let config = folder.directory.file("ssh_config")
        try """
        Host live-setup
          HostName \(server.host)
          Port \(server.port ?? 22)
          User \(server.user ?? "")
          UserKnownHostsFile /dev/null
          GlobalKnownHostsFile /dev/null
          LogLevel ERROR
        \(Self.identity(environment))
        """.write(toFile: config, atomically: true, encoding: .utf8)
        var options = SSHOptions()
        options.configFile = config
        let askpass = try AskpassServer.start(in: folder.directory)
        let command = HomeSession.inHome(home, try RemoteCommand.hostProxy(build: build))
        let connector = ServerConnector(
            makeSession: { target, keyFile, prompts throws(SSHTargetError) in
                let ssh = SSHConnection(
                    target: try SSHTarget(target, keyFile: keyFile),
                    command: command,
                    options: options,
                    directory: folder.directory,
                    askpass: askpass,
                    prompts: prompts
                )
                return HomeSession(ssh: ssh, home: home)
            },
            makeChecker: { session in HostInstaller(shell: session, binaries: binaries) },
            publicKey: { "" },
            pickKeyFile: { nil },
            onKeyFile: { _, _ in }
        )
        let card = ConnectServerModel(
            hosts: [SSHHostChoice(name: "live-setup", address: "")],
            connector: connector,
            connected: { _ in },
            closed: {}
        )
        connector.model = card
        card.pick(card.hosts[0])
        let asked = await eventually(looks: 600, every: .milliseconds(100)) {
            if case .hostKey = card.stage { return true }
            return connector.connected != nil
        }
        #expect(asked)
        print("live: card \(card.stage)")
        if case .hostKey(let type, let fingerprint) = card.stage {
            #expect(type == "ED25519" && fingerprint.hasPrefix("SHA256:"))
            card.confirm()
        }
        #expect(await eventually(looks: 600, every: .milliseconds(100)) { connector.connected != nil })
        let connected = try #require(connector.connected)
        print("live: check \(connected.check.systemName) \(connected.check.architecture) user \(connected.check.user)")
        #expect(connected.check.home == home)

        let installer = HostInstaller(shell: connected.session, binaries: binaries)
        let remote = RemoteHostClient(
            client: HostClient(
                identity: HostClient.Identity(
                    build: build,
                    client: ClientInfo(kind: .mac, id: "live-setup", name: "Live setup"),
                    requiresExactBuild: true
                )
            ),
            link: connected.session,
            installer: installer,
            systemEvents: TestSystemEvents()
        )
        let settingsFile =
            environment["DRAKKAR_LIVE_SETUP_SETTINGS"].map { URL(filePath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/settings.json")
        let claudeHere = MacAgent(
            version: environment["DRAKKAR_LIVE_SETUP_CLAUDE"].flatMap(AgentVersion.init),
            instructions: {
                let text = Data("Answer in one line.\n".utf8)
                return [
                    AgentInstructionFile(
                        path: "CLAUDE.md",
                        sha256: Self.sha256(text),
                        executable: false,
                        content: text
                    )
                ]
            },
            settings: {
                let settings = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: settingsFile))
                let carried = ClaudeSettingsTransfer.carried(from: settings.objectValue ?? [:])
                return MacAgent.Settings(carried: .object(carried.settings), left: carried.skipped)
            }
        )
        let mac = MacSide(
            agents: [.claude: claudeHere],
            origins: [ProjectOrigin(project: "Hello-World", origin: "https://github.com/octocat/Hello-World.git")],
            commitName: "Drakkar Live",
            commitEmail: "live@example.com"
        )
        let setter = ServerSetter(
            server: connected,
            remote: remote,
            installer: installer,
            build: build,
            mac: mac,
            delegate: nil
        )
        let setup = setter.makeModel()
        print("live: subtitle \(setup.subtitle)")
        for line in setup.requirements {
            print("live: requirement \(line.kind) \(line.verdict) \(line.title) \(line.command ?? "")")
        }
        setup.confirm()
        let ended = await eventually(looks: 3000, every: .milliseconds(200)) {
            setup.installItems.count == 3
                && setup.installItems.allSatisfy {
                    if case .running = $0.progress { return false }
                    return $0.progress != .waiting
                }
        }
        #expect(ended)
        for item in setup.installItems { print("live: install \(item.title) · \(item.detail) · \(item.progress)") }
        #expect(setup.installItems.map(\.progress) == [.done, .done, .done])

        // Not signed in in its own home: the account's page is asked for ahead.
        let signIn = try #require(setup.signIn(of: .claude))
        #expect(await eventually(looks: 600, every: .milliseconds(100)) { signIn.page != nil })
        print("live: sign-in page \(signIn.page?.prefix(40) ?? "none")…")
        #expect(signIn.page?.hasPrefix("https://") == true)
        #expect(await eventually(looks: 600, every: .milliseconds(100)) { !setup.serverKey.isEmpty })
        print(
            "live: key \(setup.serverKey.split(separator: " ").first ?? "") … commits \(setup.commitName) \(setup.commitEmail)"
        )

        setup.confirm()
        #expect(setup.step == .signIn(.claude))
        signIn.method = .token
        #expect(signIn.page == nil)
        setter.keepSync(of: .claude, instructions: true, connections: false)
        let claude = HostAgentSetupClient(client: remote.client, kind: .claude)
        #expect(
            await eventually(looks: 600, every: .milliseconds(100)) {
                (try? await claude.instructions().files["CLAUDE.md"]) != nil
            }
        )
        setup.checkAccess("github.com")
        #expect(await eventually(looks: 600, every: .milliseconds(100)) { setup.hostings.first?.access != .checking })
        print("live: github.com \(String(describing: setup.hostings.first?.access))")
        #expect(setup.hostings.first?.access == .fetchAndPush)

        let auth = try? await claude.authStatus()
        let concerns = MachineConcerns(signIns: auth.map { [.claude: $0] } ?? [:])
        let health = MachineState.health(of: await remote.status, concerns: concerns)
        print("live: health \(health) · link \(String(describing: MachineState.link(of: await remote.status)))")
        #expect(health == .failed(.signInExpired([.claude])))
        await remote.stop()
    }

    /// The lines of the ssh config that sign in with the key `DRAKKAR_LIVE_SETUP_KEY` names alone, for a server of the
    /// test's own; empty without it, for ssh's own keys.
    nonisolated static func identity(_ environment: [String: String]) -> String {
        guard let key = environment["DRAKKAR_LIVE_SETUP_KEY"] else { return "" }
        return "  IdentityFile \(key)\n  IdentitiesOnly yes"
    }

    nonisolated static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
