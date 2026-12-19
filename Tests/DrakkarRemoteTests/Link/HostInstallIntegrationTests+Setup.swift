import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarRemote

// In the install tests' suite: one fixture, built once, and its servers one at a time; a suite of its own would build
// the binaries at the same time in the same volume.
extension HostInstallIntegrationTests {
    /// Connect a server and its setup, as the cards drive them, on a clean Alpine server with the real
    /// `drakkar-host`: connect, check, install, online.
    @MainActor
    @Test(HangGuard(looks: 900))
    func theSetupCardsConnectCheckInstallAndComeOnline() async throws {
        let server = try await fixture.server()
        let build = fixture.current.build
        let command = try RemoteCommand.hostProxy(build: build)
        let connector = ServerConnector(
            makeSession: { target, keyFile, prompts throws(SSHTargetError) in
                SSHConnection(
                    target: try SSHTarget(target, keyFile: keyFile),
                    command: command,
                    options: server.options,
                    directory: folder.directory,
                    askpass: askpass,
                    prompts: prompts
                )
            },
            makeChecker: { session in HostInstaller(shell: session, binaries: fixture.current) },
            publicKey: { "" },
            pickKeyFile: { nil },
            onKeyFile: { _, _ in }
        )
        let card = ConnectServerModel(
            hosts: [SSHHostChoice(name: InstallServer.host, address: "drakkar@127.0.0.1")],
            connector: connector,
            connected: { _ in },
            closed: {}
        )
        connector.model = card
        card.pick(card.hosts[0])
        #expect(await eventually(looks: 600, every: .milliseconds(100)) { connector.connected != nil })
        let connected = try #require(connector.connected)
        #expect(card.stage == .connecting(.setUp))

        let installer = HostInstaller(shell: connected.session, binaries: fixture.current)
        var configuration = RemoteHostClient.Configuration()
        configuration.backoff = Backoff(first: .milliseconds(100))
        let remote = RemoteHostClient(
            client: HostClient(
                identity: HostClient.Identity(
                    build: build,
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                )
            ),
            link: connected.session,
            installer: installer,
            systemEvents: TestSystemEvents(),
            configuration: configuration
        )
        let setter = ServerSetter(
            server: connected,
            remote: remote,
            installer: installer,
            build: build,
            mac: MacSide(
                claudeVersion: nil,
                instructions: { [] },
                settings: { nil },
                origins: [ProjectOrigin(project: "drakkar", origin: "https://github.com/DenoBY/drakkar.git")]
            ),
            delegate: nil
        )
        let setup = setter.makeModel()
        #expect(setup.subtitle.hasPrefix("drakkar@127.0.0.1 · Alpine Linux"))
        // Alpine as it comes: no ssh client, git, curl or bash; nothing blocks the install.
        #expect(!setup.isBlocked)
        #expect(
            setup.requirements.first { $0.kind == .tools }?.command
                == "sudo apk add bash curl ripgrep libgcc libstdc++"
        )
        #expect(setup.requirements.contains { $0.kind == .git && $0.command == "sudo apk add git" })

        setup.confirm()
        #expect(setup.step == .install)
        let ended = await eventually(looks: 1200, every: .milliseconds(100)) {
            guard setup.installItems.count == 3 else { return false }
            return setup.installItems.allSatisfy {
                switch $0.progress {
                case .done, .failed, .interrupted: true
                case .waiting, .running, .asking: false
                }
            }
        }
        // Without all three items the lines below would index past them and end the whole test run.
        try #require(ended)
        #expect(setup.installItems.prefix(2).map(\.progress) == [.done, .done])
        #expect(setup.installItems[0].title == "Install Drakkar on the server")
        // Claude Code downloads with curl, which this server lacks: the line says so, the host is up all the same.
        #expect(setup.installItems[2].progress == .failed("The server lacks curl."))
        guard case .online(let result) = await remote.status else {
            Issue.record("not online: \(await remote.status)")
            await remote.stop()
            await server.stop()
            return
        }
        #expect(result.build == build)
        #expect(
            try await server.processes(of: "/home/drakkar/.drakkar-host/bin/\(build)/drakkar-host", running: "daemon")
                .count == 1
        )
        await remote.stop()
        await server.stop()
    }
}
