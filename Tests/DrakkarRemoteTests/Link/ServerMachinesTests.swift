import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarMachineLink
@testable import DrakkarRemote

/// The machine list over fake ssh and a host in memory: saved servers connect and show their health, what happened
/// while this Mac was away reaches the bell once, Connect a server adds a server and opens its setup.
@MainActor
@Suite(.hangGuard)
struct ServerMachinesTests {
    final class Seen {
        var sessions: [FakeSession] = []
        var cards: [FakeCard] = []
        var notified: [AwaySummary] = []
        var told: [MachineNotice] = []
    }

    /// Holds what the setup reads of this Mac until opened, so the setup's card is seen waiting for it.
    @MainActor
    final class Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        /// How many reads it holds.
        var held: Int { waiting.count }

        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    let host = ScriptedHost()
    let thisMac = ScriptedHost()
    let seen = Seen()

    init() async throws {
        try await host.answer("agentSetup.auth.status", with: ClaudeAuthStatus(method: .account, signedIn: true))
        try await host.answer("agentSetup.status", with: ClaudeSetupStatus(installed: []))
    }

    func machines(
        _ list: MemoryList,
        check: ServerCheck = .ready,
        signIns: [FakeSession.SignIn] = [],
        connectAsks: [AskpassPrompt] = [],
        gate: Gate? = nil,
        installs: HeldInstalls? = nil,
        rereads: Backoff = Backoff(first: .milliseconds(10)),
        syncing source: (any ConnectionsSourceReading)? = nil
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
            makeInstaller: { shell in ShellInstaller(shell: shell, held: installs) },
            systemEvents: TestSystemEvents(),
            sshHosts: { [SSHConfigHosts.Host(name: "dev-4", address: "deploy@dev-4", port: 2200)] },
            publicKey: { "ssh-ed25519 AAAAmac me@mac" },
            pickKeyFile: { nil },
            mac: {
                await gate?.wait()
                return MacSide(claudeVersion: nil, instructions: { [] }, settings: { nil })
            },
            show: { form in
                let card = FakeCard(form)
                seen.cards.append(card)
                return card
            },
            notify: { seen.notified.append($0) },
            tell: { seen.told.append($0) },
            tellBellRow: { _ in nil },
            withdrawBellRow: { _ in },
            activities: nil,
            macClaudeVersion: { nil },
            placedOrigins: { _ in [] }
        )
        kit.awayGathering = .milliseconds(20)
        kit.connection.backoff = Backoff(first: .milliseconds(10))
        kit.rereads = rereads
        let machines = ServerMachines(
            store: store,
            thisMac: MachineSummary(name: "This Mac", address: "Mac", kind: .thisMac),
            kit: kit,
            notices: nil,
            agentProxy: nil,
            connectionsSync: source.map {
                ConnectionsSyncRunner(machines: store, source: $0, activities: nil, debounce: .zero)
            }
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

    @Test func aTroubleTheWindowsFeedBringsShowsAtOnceAndGoesWhenDismissed() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        var saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        saved.signInMethod = "account"
        let (machines, store) = machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { machines.model.servers.first?.health == .online })
        let trouble = HostNotice(
            at: Timestamp(rawValue: 1),
            kind: .machine,
            subject: "machine:" + "git",
            trouble: .gitAccess
        )
        // The window's feed of the server's notices tells of it: the machines follow no subscription of their own.
        let id = HostID(rawValue: try #require(store.servers.first?.hostId))
        machines.noticesChanged(of: id, posted: [trouble], dismissed: [])
        #expect(machines.model.servers.first?.health == .attention(.noGitAccess))
        machines.noticesChanged(of: id, posted: [], dismissed: [trouble])
        #expect(machines.model.servers.first?.health == .online)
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
        #expect(machines.model.details["dev-1"]?.lastError == SSHFailure.signInNeeded.sentence)
        guard case .offline = machines.model.servers.first?.health else {
            Issue.record("dev-1 is \(String(describing: machines.model.servers.first?.health))")
            return
        }
        #expect(await seen.sessions.first?.answers == [])
        #expect(seen.cards.isEmpty)
        await store.stop()
    }

    @Test func aServerThatAnswersKeepsWhatItToldAndOneThatDoesNotShowsItAsLastKnown() async throws {
        let (machines, store) = try await onlineServer()
        #expect(await eventually { store.server(named: "dev-1")?.known?.commits == "Novak.J · deno@example.com" })
        let known = try #require(store.server(named: "dev-1")?.known)
        #expect(known.hostBuild == machines.model.details["dev-1"]?.hostVersion)
        #expect(known.hasGitKey == true)
        await store.stop()

        // The next launch does not reach it: its page shows what it told last.
        let password = AskpassPrompt(kind: .password, text: "me@dev-1's password: ")
        var saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        saved.signInMethod = "account"
        saved.known = ServerFacts(
            system: "Ubuntu 24.04.5 LTS",
            architecture: "x86_64",
            hostBuild: "0.1.0 (1842)",
            claudeVersion: "2.1.96",
            account: "me@example.com",
            hasGitKey: true,
            commits: "Novak.J · deno@example.com"
        )
        let (later, laterStore) = self.machines(
            MemoryList(MachineList(client: "mac-1", servers: [saved])),
            connectAsks: [password]
        )
        laterStore.start()
        #expect(await eventually { later.model.details["dev-1"]?.lastError != nil })
        let detail = try #require(later.model.details["dev-1"])
        #expect(detail.system == "Ubuntu 24.04.5 LTS" && detail.architecture == "x86_64")
        #expect(detail.hostVersion == "0.1.0 (1842)")
        #expect(detail.claude?.version == "2.1.96")
        #expect(detail.signIn?.account == "me@example.com")
        #expect(detail.git?.hasKey == true)
        #expect(detail.commits == "Novak.J · deno@example.com")
        await laterStore.stop()
    }

    /// Reconnect of a saved server whose ssh asks: the card comes up at the question, with only Connect over ssh.
    func reconnecting(_ asks: [AskpassPrompt]) async throws -> (ServerMachines, MachineStore) {
        let password = AskpassPrompt(kind: .password, text: "me@dev-1's password: ")
        let saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        let (machines, store) = machines(
            MemoryList(MachineList(client: "mac-1", servers: [saved])),
            signIns: [.init(asks: asks)],
            connectAsks: [password]
        )
        store.start()
        #expect(await eventually { machines.model.details["dev-1"]?.lastError != nil })
        machines.perform(.reconnect("dev-1"))
        #expect(await eventually { machines.signingIn["dev-1"]?.model != nil })
        return (machines, store)
    }

    /// Answers the question the reconnect card shows with `answer`.
    func answer(_ answer: String, in machines: ServerMachines) async throws {
        let card = try #require(machines.signingIn["dev-1"]?.model)
        #expect(await eventually { if case .question = card.stage { true } else { false } })
        card.secret = answer
        card.confirm()
    }

    @Test func reconnectOfAServerThatAsksShowsItsQuestionAndSignsIn() async throws {
        let password = AskpassPrompt(kind: .password, text: "me@dev-1's password: ")
        let (machines, store) = try await reconnecting([password])
        let card = try #require(machines.signingIn["dev-1"]?.model)
        #expect(card.reconnecting == ConnectServerModel.Reconnecting(jump: nil))
        #expect(card.shownSteps == [.ssh])
        #expect(card.subtitle == "dev-1 · me@dev-1")
        #expect(card.questionNote.hasPrefix("Asked once"))
        try await answer("secret", in: machines)
        #expect(await eventually { machines.signingIn.isEmpty })
        #expect(await seen.sessions.first?.answers == [.text("secret")])
        await store.stop()
    }

    @Test func thePasswordGoesAgainAfterACodeAndIsAskedAgainWhenRefused() async throws {
        let password = AskpassPrompt(kind: .password, text: "me@dev-1's password: ")
        let code = AskpassPrompt(kind: .verificationCode, text: "(me@dev-1) Verification code: ")
        let (machines, store) = try await reconnecting([password, code, password, code, password, password])
        try await answer("pw", in: machines)
        try await answer("111", in: machines)
        // The password came again after the code: Drakkar gives it itself; then the code is asked.
        try await answer("222", in: machines)
        // Asked again right after: it was not taken, and the card says so.
        let card = try #require(machines.signingIn["dev-1"]?.model)
        #expect(await eventually { card.questionRefusal == "Permission denied: me@dev-1 did not take the password." })
        try await answer("pw2", in: machines)
        #expect(await eventually { machines.signingIn.isEmpty })
        #expect(
            await seen.sessions.first?.answers
                == [.text("pw"), .text("111"), .text("pw"), .text("222"), .text("pw"), .text("pw2")]
        )
        await store.stop()
    }

    @Test func cancelOfTheReconnectCardLeavesTheServerOffline() async throws {
        let password = AskpassPrompt(kind: .password, text: "me@dev-1's password: ")
        let (machines, store) = try await reconnecting([password])
        let card = try #require(machines.signingIn["dev-1"]?.model)
        card.cancel()
        #expect(await eventually { machines.signingIn.isEmpty })
        #expect(await seen.sessions.first?.answers == [.cancel])
        guard case .offline = machines.model.servers.first?.health else {
            Issue.record("dev-1 is \(String(describing: machines.model.servers.first?.health))")
            return
        }
        await store.stop()
    }

    @Test func aServerAddedByConnectAsksItsLaterQuestionsInItsOwnSignIn() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        let password = AskpassPrompt(kind: .password, text: "deploy@dev-4's password: ")
        let (machines, store) = machines(
            MemoryList(MachineList(client: "mac-1")),
            signIns: [.init(), .init(asks: [password])]
        )
        store.start()
        await store.serversLoaded()
        machines.perform(.connectServer)
        #expect(await eventually { machines.connecting != nil })
        let connect = try #require(machines.connecting?.card)
        connect.pick(connect.hosts[0])
        #expect(await eventually { machines.setup != nil })
        machines.closeSetup(startingLink: false)

        // Connect's card is gone; its ssh, now the server's, asks again.
        let signing = Task { await machines.signIn("dev-4") }
        #expect(await eventually { machines.signingIn["dev-4"]?.model != nil })
        let card = try #require(machines.signingIn["dev-4"]?.model)
        #expect(await eventually { card.stage == .question("deploy@dev-4's password: ") })
        card.secret = "pw"
        card.confirm()
        #expect(await signing.value)
        #expect(await seen.sessions.first?.answers == [.text("pw")])
        #expect(seen.sessions.count == 1)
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

    /// A saved server, set up, online with its git: its key and the commits' name and email; ready once `reached`
    /// holds, by default its health online.
    func onlineServer(
        gate: Gate? = nil,
        until reached: (ServerMachines) -> Bool = { $0.model.servers.first?.health == .online }
    ) async throws -> (ServerMachines, MachineStore) {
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
        let (machines, store) = machines(MemoryList(MachineList(client: "mac-1", servers: [saved])), gate: gate)
        store.start()
        #expect(await eventually { reached(machines) })
        return (machines, store)
    }

    @Test func theServersPanelShowsItsGitAccessAndCommitsAndTheirLinksOpenTheirCards() async throws {
        let (machines, store) = try await onlineServer()
        #expect(await eventually { machines.model.details["dev-1"]?.commits == "Novak.J · deno@example.com" })
        #expect(machines.model.details["dev-1"]?.git != nil)
        // Continue setup… of the strip opens the setup at the first step the server lacks: it has its key.
        let detail = try #require(machines.model.details["dev-1"])
        let link = try #require(machines.model.servers.first?.banner(detail)?.action)
        #expect(link == MachineFactRow.Link("Continue setup…", .continueSetup("dev-1")))
        machines.perform(link.action)
        #expect(await eventually { machines.setup?.model.step == .project })
        #expect(machines.setup?.model.task == nil)
        machines.setup?.model.close()
        machines.perform(.showKey("dev-1"))
        #expect(await eventually { machines.setup?.model.task == .gitAccess })
        let key = try #require(machines.setup?.model)
        #expect(key.serverKey == "ssh-ed25519 AAAAsrv drakkar@dev-1")
        key.finish()
        #expect(machines.setup == nil)
        machines.perform(.changeCommitIdentity("dev-1"))
        #expect(await eventually { machines.setup?.model.task == .commits })
        let model = try #require(machines.setup?.model)
        #expect(model.commitName == "Novak.J" && model.commitEmail == "deno@example.com")
        // Done puts what is typed in place of the server's own.
        try await host.answer("gitAccess.identity.set", with: GitIdentity(name: "Other", email: "o@example.com"))
        model.commitName = "Other"
        model.commitEmail = "o@example.com"
        model.finish()
        #expect(machines.setup == nil)
        #expect(await eventually { machines.model.details["dev-1"]?.commits == "Other · o@example.com" })
        let set = try #require(await host.params(of: "gitAccess.identity.set").last ?? nil)
        let call = try JSONDecoder().decode(GitAccessCall.self, from: JSONEncoder().encode(set))
        #expect(call == .identitySet(name: "Other", email: "o@example.com", replacing: true))
        await store.stop()
    }

    @Test func theHeartbeatOfAServerOnlineGivesItsPanesOneRoundTripGoneWithTheServer() async throws {
        let (machines, store) = try await onlineServer()
        // The first PING goes out with the connection.
        #expect(await eventually { machines.model.roundTrip(to: "dev-1") != nil })
        #expect(machines.model.roundTrip(to: "This Mac") == nil)
        await machines.forget("dev-1")
        #expect(machines.model.roundTrip(to: "dev-1") == nil)
        await store.stop()
    }

    @Test func eachLinkOfTheServersPageOpensItsOwnCardNotTheSetup() async throws {
        let (machines, store) = try await onlineServer()
        let links: [(MachineAction, SetupTask)] = [
            (.showKey("dev-1"), .gitAccess),
            (.signIn("dev-1"), .signIn),
            (.changeCommitIdentity("dev-1"), .commits),
            (.addProject("dev-1"), .addProject),
            (.fixSandbox("dev-1"), .fix(.sandbox)),
        ]
        for (action, task) in links {
            machines.perform(action)
            // Up at the click as that card, without the steps.
            #expect(machines.opening?.card.task == task, "\(action)")
            #expect(await eventually { machines.setup?.model.task == task }, "\(action)")
            machines.setup?.model.close()
            #expect(machines.setup == nil)
        }
        // None of them moved the setup: the strip and Continue setup… stay where they were.
        #expect(store.servers.first?.setupStep == nil && store.servers.first?.setupCardDone == nil)
        await store.stop()
    }

    @Test func closingFixOnReadsTheSandboxAgainSoAPackageInstalledSinceTakesItsRowOff() async throws {
        let missing = SandboxCheck(bwrap: false, socat: false, userNamespaces: .allowed)
        let ready = SandboxCheck(bwrap: true, socat: true, userNamespaces: .allowed)
        try await host.answer(
            "host.check",
            with: HostCheck(sandbox: missing, machine: nil),
            HostCheck(sandbox: ready, machine: nil)
        )
        // Online only until the check comes, which says the sandbox is missing.
        let (machines, store) = try await onlineServer { $0.model.details["dev-1"]?.sandbox != nil }
        machines.perform(.fixSandbox("dev-1"))
        #expect(await eventually { machines.setup?.model.task == .fix(.sandbox) })
        machines.setup?.model.close()
        #expect(await eventually { machines.model.details["dev-1"]?.sandbox == nil })
        await store.stop()
    }

    @Test func doneOnTheSetupsLastStepTakesTheStripOffThePanelForGood() async throws {
        let (machines, store) = try await onlineServer()
        #expect(await eventually { machines.model.details["dev-1"]?.git != nil })
        func strip() -> MachineBanner? {
            machines.model.details["dev-1"].flatMap { machines.model.servers.first?.banner($0) }
        }
        #expect(strip()?.text == "Setup not finished")
        // Closed before its last step, the setup leaves the strip up, and Continue setup… picks it up where it was.
        machines.perform(.continueSetup("dev-1"))
        #expect(await eventually { machines.setup?.model.step == .project })
        let first = try #require(machines.setup?.model)
        first.back()
        #expect(first.step == .git)
        first.close()
        #expect(store.servers.first?.setupCardDone == nil)
        #expect(store.servers.first?.setupStep == "git")
        #expect(strip()?.text == "Setup not finished")
        machines.perform(.continueSetup("dev-1"))
        #expect(await eventually { machines.setup?.model.step == .git })
        // Skip, Skip, then Done: the user decided.
        let model = try #require(machines.setup?.model)
        model.skip()
        #expect(model.step == .project)
        model.skip()
        model.confirm()
        #expect(machines.setup == nil)
        #expect(store.servers.first?.setupCardDone == true)
        #expect(store.servers.first?.setupStep == nil)
        #expect(machines.model.details["dev-1"]?.projects.isEmpty == true)
        #expect(strip() == nil)
        await store.stop()
    }

    @Test func theSetupCardComesUpAtTheClickAndShowsTheStepOnceLoaded() async throws {
        let gate = Gate()
        let (machines, store) = try await onlineServer(gate: gate)
        machines.perform(.showKey("dev-1"))
        // Up at once, before the server or this Mac was asked anything.
        let opener = try #require(machines.opening)
        #expect(seen.cards.count == 1 && seen.cards.first === opener.shown)
        #expect(opener.card.model == nil && opener.card.failure == nil)
        #expect(machines.setup == nil)
        // A second click while it loads opens nothing more.
        machines.perform(.addProject("dev-1"))
        #expect(machines.opening === opener && seen.cards.count == 1)
        gate.open()
        #expect(await eventually { machines.setup?.model.task == .gitAccess })
        #expect(opener.card.model === machines.setup?.model)
        #expect(machines.setup?.shown === opener.shown && machines.opening == nil)
        #expect(seen.cards.count == 1)
        await store.stop()
    }

    @Test func closeOfTheCardWhileItLoadsOpensNoSetup() async throws {
        let gate = Gate()
        let (machines, store) = try await onlineServer(gate: gate)
        machines.perform(.showKey("dev-1"))
        let opener = try #require(machines.opening)
        // Signed in and looked at, the setup waits for what it reads of this Mac.
        #expect(await eventually { gate.held == 1 })
        opener.card.close()
        #expect(machines.opening == nil && (opener.shown as? FakeCard)?.isClosed == true)
        // A new click opens a card again; the first load ends with nowhere to show it.
        machines.perform(.showKey("dev-1"))
        let again = try #require(machines.opening)
        #expect(await eventually { gate.held == 2 })
        gate.open()
        #expect(await eventually { machines.setup?.model.task == .gitAccess })
        #expect(machines.setup?.shown === again.shown && opener.card.model == nil)
        await store.stop()
    }

    @Test func restartHostStartsAFreshDaemonThatTakesOverOverTheServersSsh() async throws {
        let (machines, store) = try await onlineServer()
        machines.perform(.restartHost("dev-1"))
        // Said at the click, before the server answered.
        #expect(machines.model.details["dev-1"]?.restarting == true)
        let session = try #require(seen.sessions.first)
        #expect(
            await eventually {
                await session.runs.contains { $0.command.line.contains("'daemon' '--replace' '--detach'") }
            }
        )
        #expect(await eventually { machines.model.details["dev-1"]?.restarting == false })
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

    @Test func aHomeOtherServersShareReachesTheRemoveSheet() async throws {
        try await host.answer("host.check", with: HostCheck(sandbox: nil, machine: HostMachine(homeSharedWith: 2)))
        let (machines, store) = try await onlineServer()
        #expect(await eventually { machines.model.details["dev-1"]?.homeSharedWith == 2 })
        await store.stop()
    }

    @Test func aHostThatDoesNotStopKeepsTheServerAndItsSheetSaysWhy() async throws {
        let (machines, store) = try await onlineServer()
        // host.shutdown is not answered: the host refuses it.
        machines.model.askToRemove("dev-1", ticking: RemoveMachineChoice(stopHost: true, deleteHostFolder: true))
        machines.model.confirmRemove()
        #expect(machines.model.removal == .stopping)
        #expect(await eventually { machines.model.removal != .stopping })
        #expect(machines.model.removal == .stopFailed(.refused(HostError.notFound.sentence)))
        #expect(store.servers.map(\.name) == ["dev-1"])
        let session = try #require(seen.sessions.first)
        #expect(await !session.runs.contains { $0.command.line.contains(HostCommands.removedLine) })
        machines.model.removeWithoutStopping()
        #expect(await eventually { store.servers.isEmpty })
        #expect(machines.model.removing == nil)
        await store.stop()
    }

    @Test func continueSetupThatCannotSignInSaysWhyInItsCardAndTriesAgain() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        let saved = SavedServer(name: "dev-1", address: "me@dev-1")
        let refused = "ssh: connect to host dev-1 port 22: Connection refused"
        let (machines, store) = machines(
            MemoryList(MachineList(client: "mac-1", servers: [saved])),
            signIns: [.init(failure: .unreachable(refused))]
        )
        store.start()
        await store.serversLoaded()
        machines.perform(.continueSetup("dev-1"))
        // Said in the setup's card, up since the click: Connect a server does not come up for it.
        let opener = try #require(machines.opening)
        #expect(await eventually { opener.card.failure == refused })
        #expect(machines.signingIn["dev-1"]?.model == nil)
        #expect(machines.setup == nil && seen.cards.count == 1)
        // Try again: the next sign-in goes through, and the setup opens in the same card.
        opener.card.retry()
        #expect(opener.card.failure == nil)
        #expect(await eventually { machines.setup != nil })
        #expect(machines.setup?.shown === opener.shown && opener.card.model != nil)
        #expect(machines.signingIn["dev-1"] == nil)
        await store.stop()
    }

    @Test func continueSetupTriesAConnectionClosedUnderItOnceWithoutAWord() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        let saved = SavedServer(name: "dev-1", address: "me@dev-1")
        let (machines, store) = machines(
            MemoryList(MachineList(client: "mac-1", servers: [saved])),
            signIns: [.init(failure: .cancelled)]
        )
        store.start()
        await store.serversLoaded()
        machines.perform(.continueSetup("dev-1"))
        #expect(await eventually { machines.setup != nil })
        // The setup's card alone: Connect a server never came up.
        #expect(seen.cards.count == 1)
        await store.stop()
    }

    @Test func aStopThatFailedSaysWhyInTheSheetsWords() {
        #expect(ServerMachines.stopFailure(HostError.offline) == .dropped)
        #expect(ServerMachines.stopFailure(HostError.notFound) == .refused(HostError.notFound.sentence))
    }

    @Test func removeWithoutStopLeavesTheHostAlone() async throws {
        let (machines, store) = try await onlineServer()
        machines.perform(.remove("dev-1", RemoveMachineChoice()))
        #expect(await eventually { store.servers.isEmpty })
        #expect(await host.params(of: "host.shutdown").isEmpty)
        await store.stop()
    }

    /// A server Connect a server added, its setup open.
    private func connected(
        _ list: MemoryList,
        installs: HeldInstalls? = nil
    ) async throws -> (ServerMachines, MachineStore) {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        let (machines, store) = machines(list, installs: installs)
        store.start()
        await store.serversLoaded()
        machines.perform(.connectServer)
        #expect(await eventually { machines.connecting != nil })
        let card = try #require(machines.connecting?.card)
        card.pick(card.hosts[0])
        #expect(await eventually { machines.setup != nil })
        return (machines, store)
    }

    @Test func cancelSetupBeforeTheInstallRemovesTheServerAtOnce() async throws {
        let list = MemoryList(MachineList(client: "mac-1"))
        let (machines, store) = try await connected(list)
        let windows = ShownWindows()
        machines.windows = windows
        let model = try #require(machines.setup?.model)
        #expect(model.hasCancelSetup)
        model.cancelSetup()
        #expect(machines.setup == nil)
        #expect(await eventually { store.servers.isEmpty && machines.model.servers.isEmpty })
        #expect(machines.model.removing == nil)
        #expect(windows.machines == 0)
        #expect(await host.params(of: "host.shutdown").isEmpty)
        await store.stop()
        #expect(await list.list.servers.isEmpty)
    }

    @Test func cancelSetupAfterTheInstallAsksRemoveMachineWithEverythingTicked() async throws {
        let (machines, store) = try await connected(MemoryList(MachineList(client: "mac-1")))
        let windows = ShownWindows()
        machines.windows = windows
        let model = try #require(machines.setup?.model)
        // Install, under way when Cancel setup stops it.
        model.confirm()
        #expect(model.step == .install)
        model.cancelSetup()
        #expect(machines.setup == nil)
        #expect(windows.machines == 1)
        #expect(machines.model.selected == "dev-4")
        #expect(machines.model.removing == "dev-4")
        #expect(machines.model.removeChoice == RemoveMachineChoice(stopHost: true, deleteHostFolder: true))
        #expect(store.servers.map(\.name) == ["dev-4"])
        await store.stop()
    }

    @Test func continueSetupOfACardClosedMidInstallTakesThatInstallUpRatherThanRunASecond() async throws {
        let installs = HeldInstalls()
        let (machines, store) = try await connected(MemoryList(MachineList(client: "mac-1")), installs: installs)
        let first = try #require(machines.setup)
        first.model.confirm()
        #expect(await eventually { installs.count == 1 })
        first.model.close()
        #expect(machines.setup == nil)

        machines.perform(.continueSetup("dev-4"))
        #expect(await eventually { machines.setup != nil })
        let again = try #require(machines.setup)
        #expect(again.setter === first.setter && again.model !== first.model)
        #expect(again.model.installItems == first.model.installItems)
        #expect(again.model.installItems.first?.progress == .running(0))
        again.model.confirm()
        #expect(again.model.step == .install)

        installs.release.open()
        #expect(await eventually { again.model.installItems.first?.progress == .done })
        #expect(installs.count == 1)
        await store.stop()
    }

    @Test func quittingWithTheSetupOpenStopsTheSignInWaitingForItsCode() async throws {
        try await host.answer("agentSetup.auth.login", with: StreamedAnswer(streamId: 41))
        let (machines, store) = try await onlineServer()
        machines.perform(.signIn("dev-1"))
        #expect(await eventually { machines.setup?.model.task == .signIn })
        #expect(await eventually { await !host.params(of: "agentSetup.auth.login").isEmpty })
        let login = try #require(await host.params(of: "agentSetup.auth.login").first ?? nil)
        let id = try #require(login.objectValue?["authLogin"]?.objectValue?["id"])

        await machines.closeCards()

        #expect(machines.setup == nil)
        #expect(
            await eventually {
                await host.params(of: "agentSetup.stop").map { $0?.objectValue?["stop"]?.objectValue?["id"] } == [id]
            }
        )
        await store.stop()
    }

    @Test func aSetupOpenedOnAServerSetUpBeforeOffersNoCancelSetup() async throws {
        let (machines, store) = try await onlineServer()
        machines.perform(.continueSetup("dev-1"))
        #expect(await eventually { machines.setup != nil })
        #expect(machines.setup?.model.task == nil)
        #expect(machines.setup?.model.hasCancelSetup == false)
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
        // Closed midway: the machine keeps the step, which its panel names and Continue setup… opens.
        machines.closeSetup(startingLink: false)
        #expect(store.servers.first?.setupStep == "requirements")
        #expect(machines.model.details["dev-4"]?.setupStep == .requirements)
        machines.perform(.continueSetup("dev-4"))
        #expect(await eventually { machines.setup != nil })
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

/// The installs of every `ShellInstaller` of a test, each held until the test lets them go.
final class HeldInstalls: Sendable {
    let release = Latch()
    private let started = Mutex(0)

    /// How many installs began.
    var count: Int { started.withLock { $0 } }

    func install() async {
        started.withLock { $0 += 1 }
        await release.wait()
    }
}

/// An installer over a fake session that installs nothing, at once unless its installs are held.
actor ShellInstaller: HostInstalling, ServerChecking {
    let shell: any RemoteShell
    let held: HeldInstalls?

    init(shell: any RemoteShell, held: HeldInstalls? = nil) {
        self.shell = shell
        self.held = held
    }

    func check() async throws(HostInstallFailure) -> ServerCheck {
        guard let session = shell as? FakeSession else { return .ready }
        return await session.check
    }

    /// Tells nothing of the host folder: an install goes on.
    func installedHost() async throws(HostInstallFailure) -> InstalledHost { .unreadable }

    func install() async throws(HostInstallFailure) {
        await held?.install()
    }
}

/// Counts what the machine screens brought forward in the windows.
@MainActor
private final class ShownWindows: MachineWindows {
    private(set) var machines = 0

    func openInTab(_ command: String) {}
    func showWelcome() {}

    func showMachines() {
        machines += 1
    }
}
