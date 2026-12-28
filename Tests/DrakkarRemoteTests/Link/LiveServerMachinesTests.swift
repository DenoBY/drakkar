import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarMachineLink
@testable import DrakkarRemote

/// The machine list against a real server, by hand only, with the environment of ``LiveMachineSetupTests``: Connect a
/// server adds it, its link installs the host and comes online, and a later launch reaches it again by its `hostId`.
///
/// Nothing installs Claude Code: the setup closes before its install, and the link installs the host alone.
@MainActor
@Suite(
    "Machine list on a live server",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_SETUP_SERVER"] != nil)
)
struct LiveServerMachinesTests {
    let environment = ProcessInfo.processInfo.environment

    final class Seen {
        var cards: [FakeCard] = []
    }

    struct Launch {
        let machines: ServerMachines
        let store: MachineStore
    }

    /// One launch of the app's machine list over `list`; `asks` makes ssh ask for the host key through the card.
    func launch(_ list: MemoryList, folder: ShortDirectory, askpass: AskpassServer, asks: Bool, seen: Seen) throws
        -> Launch
    {
        let server = try SSHTarget(address: try #require(environment["DRAKKAR_LIVE_SETUP_SERVER"]))
        let home = try #require(environment["DRAKKAR_LIVE_SETUP_HOME"])
        let build = try #require(environment["DRAKKAR_LIVE_SETUP_BUILD"])
        let binaries = HostBinaries(folder: try #require(environment["DRAKKAR_LIVE_SETUP_BINARIES"]), build: build)
        let config = folder.directory.file(asks ? "ssh_config_ask" : "ssh_config")
        try """
        Host live-setup
          HostName \(server.host)
          Port \(server.port ?? 22)
          User \(server.user ?? "")
          UserKnownHostsFile /dev/null
          GlobalKnownHostsFile /dev/null
          StrictHostKeyChecking \(asks ? "ask" : "accept-new")
          LogLevel ERROR
        \(LiveMachineSetupTests.identity(environment))
        """.write(toFile: config, atomically: true, encoding: .utf8)
        var options = SSHOptions()
        options.configFile = config
        let command = LiveMachineSetupTests.HomeSession.inHome(home, try RemoteCommand.hostProxy(build: build))
        let thisMac = ScriptedHost()
        let store = MachineStore(
            thisMac: LocalHost(hostId: HostID(rawValue: "mac"), build: "100") {
                let (client, hostEnd) = InMemoryTransport.pair()
                await thisMac.accept(hostEnd)
                return client
            }
        )
        let kit = ServerKit(
            build: build,
            macName: "Mac",
            makeSession: { target, keyFile, prompts throws(SSHTargetError) in
                let ssh = SSHConnection(
                    target: try SSHTarget(target, keyFile: keyFile),
                    command: command,
                    options: options,
                    directory: folder.directory,
                    askpass: askpass,
                    prompts: prompts
                )
                return LiveMachineSetupTests.HomeSession(ssh: ssh, home: home)
            },
            makeInstaller: { shell in HostInstaller(shell: shell, binaries: binaries) },
            systemEvents: MacSystemEvents(),
            sshHosts: { await SSHConfigHosts.read(options) },
            publicKey: { "" },
            pickKeyFile: { nil },
            mac: { MacSide(agents: [:]) },
            show: { form in
                let card = FakeCard(form)
                seen.cards.append(card)
                return card
            },
            notify: { _ in },
            tell: { _ in },
            tellBellRow: { _ in nil },
            withdrawBellRow: { _ in },
            checkForUpdates: {},
            activities: nil,
            macAgentVersions: { [:] },
            placedOrigins: { _ in [] }
        )
        let machines = ServerMachines(
            store: store,
            thisMac: MachineSummary(name: "This Mac", address: "Mac", kind: .thisMac),
            kit: kit,
            notices: nil,
            agentProxy: nil,
            connectionsSync: nil,
            serverDevices: nil
        )
        store.keepServers(in: list) { [weak machines] saved, client in
            machines?.link(for: saved, client: client) ?? ServerMachines.noLink(named: saved.name)
        }
        store.start()
        return Launch(machines: machines, store: store)
    }

    @Test(HangGuard(looks: 3000))
    func connectAddsTheServerAndALaterLaunchReachesItAgain() async throws {
        let folder = try ShortDirectory()
        let askpass = try AskpassServer.start(in: folder.directory)
        let list = MemoryList(MachineList(client: "live-mac"))
        let seen = Seen()

        let first = try launch(list, folder: folder, askpass: askpass, asks: true, seen: seen)
        await connect(first, list: list)
        await first.store.stop()
        #expect(await list.list.servers.first?.lastSeen != nil)
        guard let hostId = await list.list.servers.first?.hostId else {
            Issue.record("the first launch never came online")
            await askpass.stop()
            return
        }

        let second = try launch(list, folder: folder, askpass: askpass, asks: false, seen: seen)
        let again = await eventually(looks: 1200, every: .milliseconds(100)) {
            second.machines.model.servers.first?.health == .attention(.setupUnfinished)
        }
        print("live: second launch \(second.machines.model.servers.map { "\($0.name) \($0.health.word)" })")
        #expect(again)
        #expect(second.store.server(named: "live-setup")?.hostId == hostId)
        await second.store.stop()
        await askpass.stop()
    }

    /// A shell there runs as `xterm-ghostty`, outlives Restart host, and goes with Remove machine with Stop and Delete.
    ///
    /// Only with `DRAKKAR_LIVE_SETUP_THROWAWAY`: Remove deletes the host's folder in the home, so the server must be the
    /// test's own.
    @Test(
        HangGuard(looks: 3000),
        .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_SETUP_THROWAWAY"] != nil)
    )
    func aShellOutlivesRestartHostAndRemoveStopsTheHostAndDeletesItsFolder() async throws {
        let folder = try ShortDirectory()
        let askpass = try AskpassServer.start(in: folder.directory)
        defer { Task { await askpass.stop() } }
        let list = MemoryList(MachineList(client: "live-mac"))
        let launch = try launch(list, folder: folder, askpass: askpass, asks: true, seen: Seen())
        await connect(launch, list: list)
        let name = "live-setup"
        let remote = try #require(launch.machines.remotes[name])
        let session = try #require(launch.machines.sessions[name])
        guard case .online(let first) = await remote.status else {
            Issue.record("not online")
            return
        }
        // A shell, as an agent's session: it tells its terminal, then waits.
        let check =
            "{ echo TERM=$TERM; infocmp -x xterm-ghostty >/dev/null 2>&1 && echo terminfo-ok "
            + "|| echo terminfo-missing; } >\"$HOME/term-check.txt\"; exec sleep 600"
        let opened = try await remote.client.call(
            .terminalOpen,
            TerminalOpenParams(
                cwd: nil,
                command: ["/bin/sh", "-c", check],
                environment: [:],
                size: TerminalSize(cols: 80, rows: 24)
            )
        )
        guard case .session(let shell) = opened else {
            Issue.record("not a session: \(opened)")
            return
        }
        let read = RemoteCommand(["/bin/sh", "-c", "cat \"$HOME/term-check.txt\""])
        var told = ""
        _ = await eventually(looks: 600, every: .milliseconds(100)) {
            told = (try? await session.run(read, input: [], limit: .seconds(10)))?.output ?? ""
            return told.contains("terminfo")
        }
        print("live: shell \(told.split(separator: "\n").joined(separator: " "))")
        #expect(told.contains("TERM=xterm-ghostty") && told.contains("terminfo-ok"))

        launch.machines.perform(.restartHost(name))
        let restarted = await eventually(looks: 1800, every: .milliseconds(100)) {
            guard case .online(let now) = await remote.status else { return false }
            return now.runId != first.runId
        }
        print("live: restarted \(restarted)")
        #expect(restarted)
        let listed = try await remote.client.call(.terminalList, Empty()).map(\.sessionId)
        print("live: sessions after the restart \(listed)")
        #expect(listed.contains(shell))

        launch.machines.perform(.remove(name, RemoveMachineChoice(stopHost: true, deleteHostFolder: true)))
        #expect(await eventually(looks: 1200, every: .milliseconds(100)) { launch.store.servers.isEmpty })
        await launch.store.stop()
    }

    /// Connect a server in `launch`, its setup closed before the install: the link installs the host on its own.
    private func connect(_ first: Launch, list: MemoryList) async {
        await first.store.serversLoaded()
        first.machines.perform(.connectServer)
        #expect(await eventually(looks: 100, every: .milliseconds(100)) { first.machines.connecting != nil })
        guard let card = first.machines.connecting?.card else { return }
        #expect(card.hosts.map(\.name) == ["live-setup"])
        card.pick(card.hosts[0])
        #expect(await eventually(looks: 600, every: .milliseconds(100)) { card.stage != .connecting(.ssh) })
        print("live: card \(card.stage)")
        if case .hostKey(let type, let fingerprint) = card.stage {
            #expect(type == "ED25519" && fingerprint.hasPrefix("SHA256:"))
            card.confirm()
        }
        #expect(await eventually(looks: 600, every: .milliseconds(100)) { first.machines.setup != nil })
        guard let setup = first.machines.setup else { return }
        print("live: setup \(setup.model.subtitle) \(setup.model.requirements.map(\.title))")
        // Closed before its install: the link installs the host on its own and comes online.
        setup.model.close()
        let online = await eventually(looks: 1800, every: .milliseconds(100)) {
            first.machines.model.servers.first?.health == .attention(.setupUnfinished)
        }
        print("live: first launch \(first.machines.model.servers.map { "\($0.name) \($0.health.word)" })")
        #expect(online)
    }
}
