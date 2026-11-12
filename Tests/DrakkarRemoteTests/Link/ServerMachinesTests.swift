import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation
import Testing

@testable import DrakkarMachineLink
@testable import DrakkarRemote

/// The machine list over fake ssh and a host in memory: saved servers connect and show their health, what happened
/// while this Mac was away reaches the bell once, Connect a server adds a server and opens its setup.
@MainActor
@Suite(.hangGuard)
struct ServerMachinesTests {
    actor MemoryList: MachineListStore {
        var list: MachineList

        init(_ list: MachineList) {
            self.list = list
        }

        func load() -> MachineList { list }
        func save(_ list: MachineList) { self.list = list }
    }

    final class Seen {
        var sessions: [FakeSession] = []
        var cards: [MachineCard] = []
        var notified: [AwaySummary] = []
    }

    let host = ScriptedHost()
    let thisMac = ScriptedHost()
    let seen = Seen()

    init() async throws {
        try await host.answer("claude.auth.status", with: ClaudeAuthStatus(method: .account, signedIn: true))
        try await host.answer("claude.status", with: ClaudeSetupStatus(installed: []))
    }

    func machines(
        _ list: MemoryList,
        check: ServerCheck = .ready,
        signIns: [FakeSession.SignIn] = [],
        connectAsks: [AskpassPrompt] = []
    ) -> (ServerMachines, MachineStore) {
        let (host, thisMac, seen) = (host, thisMac, seen)
        let store = MachineStore(
            thisMac: LocalHost(hostId: HostID(rawValue: "mac"), build: "100") {
                let (client, hostEnd) = InMemoryTransport.pair()
                await thisMac.accept(hostEnd)
                return client
            }
        )
        var kit = ServerKit(
            build: "100",
            makeSession: { _, _, prompts in
                let session = FakeSession(
                    prompts: prompts,
                    check: check,
                    signIns: signIns,
                    connectAsks: connectAsks,
                    host: host
                )
                seen.sessions.append(session)
                return session
            },
            makeInstaller: { shell in ShellInstaller(shell: shell) },
            systemEvents: TestSystemEvents(),
            sshHosts: { [SSHConfigHosts.Host(name: "dev-4", address: "deploy@dev-4", port: 2200)] },
            publicKey: { "ssh-ed25519 AAAAmac me@mac" },
            pickKeyFile: { nil },
            mac: { MacSide(claudeVersion: nil, instructions: { [] }, settings: { nil }) },
            show: { seen.cards.append($0) },
            notify: { seen.notified.append($0) }
        )
        kit.awayGathering = .milliseconds(20)
        kit.connection.backoff = Backoff(first: .milliseconds(10))
        let machines = ServerMachines(
            store: store,
            thisMac: MachineSummary(name: "This Mac", address: "Mac", kind: .thisMac),
            kit: kit
        )
        store.keepServers(in: list) { [weak machines] saved, client in
            machines?.link(for: saved, client: client) ?? ServerMachines.noLink(named: saved.name)
        }
        return (machines, store)
    }

    static func page(events: Int, waiting: Int, complete: Bool) -> NoticesPage {
        NoticesPage(
            position: NoticePosition(journal: journal, seq: 9),
            complete: complete,
            more: false,
            notices: [],
            dismissed: [],
            summary: NoticeSummary(events: events, waiting: waiting)
        )
    }

    static let journal = UUID()

    @Test func aSavedServerConnectsAndShowsItsHealth() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        var saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        saved.signInMethod = "account"
        let list = MemoryList(MachineList(client: "mac-1", servers: [saved]))
        let (machines, store) = machines(list)
        store.start()
        #expect(await eventually { machines.model.servers.first?.health == .online })
        #expect(store.server(named: "dev-1")?.hostId == "server-1")
        #expect(machines.model.details["dev-1"]?.signIn?.method == .account)
        #expect(seen.notified.isEmpty)
        await store.stop()
        #expect(await list.list.servers.first?.hostId == "server-1")
        #expect(await seen.sessions.first?.closed == 1)
    }

    @Test func whatHappenedAwayReachesTheBellAndOneNotification() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        var saved = SavedServer(name: "dev-1", address: "me@dev-1", hostId: "server-1", setupFinished: true)
        saved.lastSeen = Date(timeIntervalSinceNow: -3600)
        let (machines, store) = machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { machines.model.servers.first?.health == .online })
        // Two listings of what the host posted meanwhile, as its feed of notices tells them: one summary of both.
        machines.cameBack(host: HostID(rawValue: "server-1"), NoticeSummary(events: 2, waiting: 1))
        machines.cameBack(host: HostID(rawValue: "server-1"), NoticeSummary(events: 3, waiting: 1))
        machines.cameBack(host: HostID(rawValue: "unknown"), NoticeSummary(events: 5, waiting: 0))
        #expect(await eventually { seen.notified.count == 1 })
        #expect(seen.notified.first?.events == 3)
        #expect(seen.notified.first?.waiting == 1)
        #expect(machines.bell.away?.machines == ["dev-1"])
        // Since the server was last seen before it answered, not since it answered.
        let since = MachineTime.words(saved.lastSeen ?? Date(), now: Date(), calendar: .current)
        #expect(machines.bell.away?.since == since)
        await store.stop()
    }

    @Test func aTroubleTheHostPostsWhileConnectedShowsAtOnce() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        try await host.answer(
            "events.subscribe",
            with: EventsSubscribeResult(
                hostId: HostID(rawValue: "server-1"),
                head: 0,
                snapshots: nil,
                events: [],
                runId: host.runId
            )
        )
        var saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        saved.signInMethod = "account"
        let (machines, store) = machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { machines.model.servers.first?.health == .online })
        #expect(await eventually { await !host.params(of: "events.subscribe").isEmpty })
        var page = Self.page(events: 0, waiting: 0, complete: true)
        let trouble = HostNotice(
            at: Timestamp(rawValue: 1),
            kind: .machine,
            subject: "machine:git",
            trouble: .gitAccess
        )
        page.notices = [trouble]
        try await host.answer("notices.list", with: page)

        try await host.push(
            HostEvent(
                hostId: HostID(rawValue: "server-1"),
                seq: 1,
                topic: .notices,
                key: trouble.subject,
                kind: "posted",
                payload: try JSONValue(encoding: NoticeChange.posted(trouble)),
                at: Timestamp(rawValue: 1),
                runId: host.runId
            )
        )

        #expect(await eventually { machines.model.servers.first?.health != .online })
        await store.stop()
    }

    @Test func aServerWithoutSetupNeedsAttention() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        let saved = SavedServer(name: "dev-1", address: "me@dev-1")
        let (machines, store) = machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { machines.model.servers.first?.health == .attention(.setupUnfinished) })
        await store.stop()
    }

    @Test func aSavedServerThatAsksWaitsForReconnectWithTheReason() async throws {
        let password = AskpassPrompt(kind: .password, text: "me@dev-1's password: ")
        let saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        let (machines, store) = machines(
            MemoryList(MachineList(client: "mac-1", servers: [saved])),
            connectAsks: [password]
        )
        store.start()
        #expect(await eventually { machines.model.details["dev-1"]?.lastError != nil })
        #expect(machines.model.details["dev-1"]?.lastError == SSHFailure.signInNeeded.words)
        guard case .offline = machines.model.servers.first?.health else {
            Issue.record("dev-1 is \(String(describing: machines.model.servers.first?.health))")
            return
        }
        #expect(await seen.sessions.first?.answers == [])
        #expect(seen.cards.isEmpty)
        await store.stop()
    }

    @Test func aServerOfTheConfigTakesTheConfigsPort() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        let saved = SavedServer(name: "dev-4", address: "deploy@dev-4", configHost: "dev-4", setupFinished: true)
        let list = MemoryList(MachineList(client: "mac-1", servers: [saved]))
        let (machines, store) = machines(list)
        store.start()
        #expect(await eventually { machines.model.details["dev-4"]?.port == 2200 })
        #expect(store.server(named: "dev-4")?.port == 2200)
        await store.stop()
        #expect(await list.list.servers.first?.port == 2200)
    }

    @Test func quittingWithConnectOpenClosesItsSsh() async throws {
        let password = AskpassPrompt(kind: .password, text: "deploy@dev-4's password: ")
        let (machines, store) = machines(
            MemoryList(MachineList(client: "mac-1")),
            signIns: [.init(asks: [password])]
        )
        store.start()
        await store.serversLoaded()
        machines.perform(.connectServer)
        #expect(await eventually { machines.connecting != nil })
        let card = try #require(machines.connecting?.card)
        card.pick(card.hosts[0])
        #expect(await eventually { card.stage == .question("deploy@dev-4's password: ") })
        await machines.closeCards()
        #expect(machines.connecting == nil)
        #expect(await seen.sessions.first?.closed == 1)
        #expect(store.servers.isEmpty)
        await store.stop()
    }

    /// A saved server, set up, online with its git: its key and the commits' name and email.
    private func onlineServer() async throws -> (ServerMachines, MachineStore) {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        try await host.answer(
            "gitAccess.status",
            with: GitAccessStatus(
                key: GitAccessKey(publicKey: "ssh-ed25519 AAAAsrv drakkar@dev-1"),
                identity: GitIdentity(name: "Novak.J", email: "deno@example.com"),
                remote: nil
            )
        )
        var saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        saved.signInMethod = "account"
        let (machines, store) = machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { machines.model.servers.first?.health == .online })
        return (machines, store)
    }

    @Test func theServersPanelShowsItsGitAccessAndCommitsAndTheirLinksOpenTheSetupAtGitAccess() async throws {
        let (machines, store) = try await onlineServer()
        #expect(await eventually { machines.model.details["dev-1"]?.commits == "Novak.J · deno@example.com" })
        #expect(machines.model.details["dev-1"]?.git != nil)
        machines.perform(.showKey("dev-1"))
        #expect(await eventually { machines.setup?.model.step == .git })
        let model = try #require(machines.setup?.model)
        #expect(model.serverKey == "ssh-ed25519 AAAAsrv drakkar@dev-1")
        #expect(model.commitName == "Novak.J" && model.commitEmail == "deno@example.com")
        #expect(SetupStep.listed.filter(model.isPassed) == [.requirements, .install, .signIn])
        // Change… puts what is typed in place of the server's own.
        try await host.answer("gitAccess.identity.set", with: GitIdentity(name: "Other", email: "o@example.com"))
        model.commitName = "Other"
        model.commitEmail = "o@example.com"
        model.confirm()
        #expect(await eventually { machines.model.details["dev-1"]?.commits == "Other · o@example.com" })
        let set = try #require(await host.params(of: "gitAccess.identity.set").last ?? nil)
        let call = try JSONDecoder().decode(GitAccessCall.self, from: JSONEncoder().encode(set))
        #expect(call == .identitySet(name: "Other", email: "o@example.com", replacing: true))
        model.close()
        machines.perform(.addProject("dev-1"))
        #expect(await eventually { machines.setup?.model.step == .project })
        await store.stop()
    }

    @Test func restartHostStartsAFreshDaemonThatTakesOverOverTheServersSsh() async throws {
        let (machines, store) = try await onlineServer()
        machines.perform(.restartHost("dev-1"))
        let session = try #require(seen.sessions.first)
        #expect(
            await eventually { await session.runs.contains { $0.command.line.contains("daemon --replace --detach") } }
        )
        await store.stop()
    }

    @Test func removeWithStopStopsTheHostWithItsSessionsThenDeletesItsFolder() async throws {
        let (machines, store) = try await onlineServer()
        try await host.answer("host.shutdown", with: Empty())
        machines.perform(.remove("dev-1", RemoveMachineChoice(stopHost: true, deleteHostFolder: true)))
        #expect(await eventually { store.servers.isEmpty })
        let stop = await host.params(of: "host.shutdown")
        #expect(stop.count == 1 && stop.first??.objectValue?["endingSessions"] == .bool(true), "\(stop)")
        let session = try #require(seen.sessions.first)
        #expect(await session.runs.contains { $0.command.line.contains(HostCommands.removedLine) })
        await store.stop()
    }

    @Test func removeWithoutStopLeavesTheHostAlone() async throws {
        let (machines, store) = try await onlineServer()
        machines.perform(.remove("dev-1", RemoveMachineChoice()))
        #expect(await eventually { store.servers.isEmpty })
        #expect(await host.params(of: "host.shutdown").isEmpty)
        await store.stop()
    }

    @Test func connectAddsTheServerAndOpensItsSetup() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        let list = MemoryList(MachineList(client: "mac-1"))
        let (machines, store) = machines(list)
        store.start()
        await store.serversLoaded()
        machines.perform(.connectServer)
        #expect(await eventually { machines.connecting != nil })
        let card = try #require(machines.connecting?.card)
        card.pick(card.hosts[0])
        #expect(await eventually { machines.setup != nil })
        #expect(machines.connecting == nil)
        #expect(store.servers.map(\.name) == ["dev-4"])
        #expect(store.servers.first?.configHost == "dev-4")
        #expect(store.servers.first?.port == 2200)
        #expect(store.servers.first?.setupFinished == false)
        #expect(seen.cards.count == 2)
        #expect(machines.model.servers.map(\.name) == ["dev-4"])
        // Done with the setup: the sign-in step kept the consents and the setup counts as finished.
        machines.setup?.setter.keepSync(instructions: false, connections: true)
        #expect(store.servers.first?.setupFinished == true)
        #expect(store.servers.first?.syncInstructions == false)
        machines.perform(.remove("dev-4", RemoveMachineChoice()))
        #expect(await eventually { store.servers.isEmpty })
        #expect(machines.setup == nil)
        await store.stop()
        #expect(await list.list.servers.isEmpty)
    }
}

/// An installer over a fake session that installs nothing.
actor ShellInstaller: HostInstalling, ServerChecking {
    let shell: any RemoteShell

    init(shell: any RemoteShell) {
        self.shell = shell
    }

    func check() async throws(HostInstallFailure) -> ServerCheck {
        guard let session = shell as? FakeSession else { return .ready }
        return await session.check
    }

    func install() async throws(HostInstallFailure) {}
}
