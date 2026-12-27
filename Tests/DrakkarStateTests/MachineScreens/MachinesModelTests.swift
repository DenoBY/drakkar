import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

/// Records what the user asks of the machines.
@MainActor
final class RecordedMachineActions: MachineActing {
    var performed: [MachineAction] = []

    func perform(_ action: MachineAction) { performed.append(action) }
}

@MainActor
struct MachinesModelTests {
    static let thisMac = MachineSummary(name: "This Mac", address: "MacBook Pro", kind: .thisMac)
    static let dev1 = MachineSummary(name: "dev-1", address: "deploy@10.0.4.12")
    static let home = MachineSummary(name: "home", address: "me@home", health: .offline(since: "14:02"))
    static let drakkar = URL(filePath: "/Users/me/Projects/drakkar/", directoryHint: .isDirectory)
    static let kitty = URL(filePath: "/Users/me/Projects/kitty/", directoryHint: .isDirectory)

    func model(_ actions: RecordedMachineActions? = nil) -> MachinesModel {
        let model = MachinesModel(
            thisMac: Self.thisMac,
            servers: [Self.dev1, Self.home],
            places: [Self.drakkar: [MachinePlace(machine: Self.dev1, path: "~/projects/drakkar")]]
        )
        model.delegate = actions
        return model
    }

    @Test func healthSetsTheLabelsToneAndWords() {
        #expect(MachineHealth.online.tone == .normal)
        #expect(MachineHealth.updating.tone == .normal)
        #expect(MachineHealth.offline(since: "14:02").tone == .offline)
        #expect(MachineHealth.offline(since: "14:02").word == "offline since 14:02")
        #expect(MachineHealth.attention(.signInExpiring(.claude, days: 12, method: .token)).tone == .attention)
        #expect(MachineHealth.failed(.signInExpired([.claude])).tone == .error)
        #expect(!MachineHealth.offline(since: "14:02").isReachable)
        #expect(MachineHealth.failed(.signInExpired([.claude])).isReachable)
    }

    @Test func welcomeListsTheProjectsOfTheMachinePickedAndAgainAllOnASecondClick() {
        let model = model()
        let roots = [Self.drakkar, Self.kitty]
        #expect(model.projectCount(on: "This Mac", of: roots) == 2)
        #expect(model.projectCount(on: "dev-1", of: roots) == 1)
        #expect(model.projectCount(on: "home", of: roots) == 0)
        model.filterWelcome(by: "dev-1")
        #expect(model.showsOnWelcome(Self.drakkar))
        #expect(!model.showsOnWelcome(Self.kitty))
        model.filterWelcome(by: "dev-1")
        #expect(model.welcomeFilter == nil)
        model.filterWelcome(by: "This Mac")
        #expect(model.showsOnWelcome(Self.kitty))
    }

    @Test func thePanelShowsThePickedMachineElseTheFirstServer() {
        let model = model()
        #expect(model.shown == Self.dev1)
        model.selected = "This Mac"
        #expect(model.shown == Self.thisMac)
        let alone = MachinesModel(thisMac: Self.thisMac)
        #expect(alone.shown == Self.thisMac)
        #expect(!alone.hasServers)
    }

    @Test func aRenameIsCheckedAgainstTheOtherMachinesAndTheServersPageStaysPicked() {
        let model = model()
        #expect(model.nameProblem("Dev-1", renaming: "dev-1") == nil)
        #expect(model.nameProblem("HOME", renaming: "dev-1") == "Another machine is named home.")
        #expect(model.nameProblem("This Mac", renaming: "dev-1") == "Another machine is named This Mac.")
        model.selected = "dev-1"
        model.welcomeFilter = "dev-1"
        model.renameRequest = "dev-1"
        model.renamed("dev-1", to: "hetzner")
        #expect(model.selected == "hetzner")
        #expect(model.welcomeFilter == "hetzner")
        #expect(model.renameRequest == nil)
    }

    @Test func removeAsksForServersOnlyAndHandsOverWhatWasTicked() {
        let actions = RecordedMachineActions()
        let model = model(actions)
        model.askToRemove("This Mac")
        #expect(model.removing == nil)
        model.askToRemove("dev-1")
        #expect(model.removing == "dev-1")
        #expect(model.removeChoice == RemoveMachineChoice())
        // Delete needs Stop: alone it stays off.
        model.toggleDeleteHostFolder()
        #expect(model.removeChoice == RemoveMachineChoice())
        model.toggleStopHost()
        model.toggleDeleteHostFolder()
        #expect(model.removeChoice == RemoveMachineChoice(stopHost: true, deleteHostFolder: true))
        model.toggleStopHost()
        #expect(model.removeChoice == RemoveMachineChoice())
        model.confirmRemove()
        #expect(model.removing == nil)
        #expect(actions.performed == [.remove("dev-1", RemoveMachineChoice())])
        #expect(RemoveMachineChoice(stopHost: true, deleteHostFolder: true).deleteHostFolder)
    }

    @Test func aServerWithANewerDrakkarAsksForTheUpdateOfThisMac() {
        let newer = NewerServer(server: "0.13.0", mac: "0.12.1")
        let health = MachineHealth.failed(.serverIsNewer(newer))
        #expect(!health.isReachable && !health.isConnected && !health.takesWorkspaces)
        let server = MachineSummary(name: "dev-1", address: "me@dev-1", health: health)
        #expect(server.headline(MachineDetail()).hasPrefix("on a newer Drakkar"))
        #expect(
            server.banner(MachineDetail())
                == MachineBanner(
                    look: .error,
                    title: "Newer Drakkar on dev-1",
                    text: "This server runs Drakkar 0.13.0, and this Mac has 0.12.1. Update Drakkar on this Mac to use "
                        + "it. Agents on the server keep running.",
                    action: .init("Update Drakkar…", .updateDrakkar)
                )
        )
    }

    @Test func useThisServerAsksOnlyOfAServerInstalledAgainAndFollowsItsName() {
        let actions = RecordedMachineActions()
        let reinstalled = MachineSummary(name: "HardBox", address: "root@203.0.113.148", health: .failed(.reinstalled))
        let model = MachinesModel(thisMac: Self.thisMac, servers: [Self.dev1, reinstalled])
        model.delegate = actions
        #expect(MachineHealth.failed(.reinstalled).tone == .error)
        #expect(!MachineHealth.failed(.reinstalled).isConnected)
        model.askToUseServer("dev-1")
        #expect(model.usingServer == nil)
        model.askToUseServer("HardBox")
        model.renamed("HardBox", to: "box")
        #expect(model.usingServer == "box")
        model.cancelUseServer()
        #expect(model.usingServer == nil && actions.performed.isEmpty)
        model.usingServer = "box"
        model.confirmUseServer()
        #expect(model.usingServer == nil)
        #expect(actions.performed == [.useServer("box")])
        // Removed meanwhile, its sheet goes with it.
        model.usingServer = "box"
        model.removed("box")
        #expect(model.usingServer == nil)
    }

    @Test func removeTickedAheadKeepsItsTicksWhileTheHostStops() {
        let actions = RecordedMachineActions()
        let model = model(actions)
        let all = RemoveMachineChoice(stopHost: true, deleteHostFolder: true)
        model.askToRemove("dev-1", ticking: all)
        #expect(model.removeChoice == all)
        model.confirmRemove()
        #expect(model.removal == .stopping)
        model.toggleStopHost()
        model.toggleDeleteHostFolder()
        #expect(model.removeChoice == all)
        #expect(actions.performed == [.remove("dev-1", all)])
        model.removed("dev-1")
        #expect(model.removeChoice == RemoveMachineChoice())
    }

    @Test func removeWithStopWaitsForTheHostAndKeepsTheServerWhenItDidNotStop() {
        let actions = RecordedMachineActions()
        let model = model(actions)
        let stop = RemoveMachineChoice(stopHost: true, deleteHostFolder: true)
        model.askToRemove("dev-1", ticking: stop)
        model.confirmRemove()
        #expect(model.removing == "dev-1")
        #expect(model.removal == .stopping)
        // Neither Cancel nor a second Remove while it stops.
        model.cancelRemove()
        model.confirmRemove()
        #expect(model.removing == "dev-1")
        #expect(actions.performed == [.remove("dev-1", stop)])
        model.stopFailed("dev-1", .stayedOffline(seconds: 20))
        #expect(model.removal == .stopFailed(.stayedOffline(seconds: 20)))
        model.confirmRemove()
        #expect(model.removal == .stopping)
        model.stopFailed("dev-1", .dropped)
        model.removeWithoutStopping()
        #expect(model.removing == nil)
        #expect(model.removal == nil)
        #expect(actions.performed.last == .remove("dev-1", RemoveMachineChoice()))
    }

    @Test func aRemovedServerTakesItsSheetAndCancelChangesNothing() {
        let model = model()
        model.askToRemove("dev-1", ticking: RemoveMachineChoice(stopHost: true))
        model.confirmRemove()
        model.removed("home")
        #expect(model.removing == "dev-1")
        model.removed("dev-1")
        #expect(model.removing == nil)
        #expect(model.removal == nil)
        model.askToRemove("dev-1")
        model.cancelRemove()
        #expect(model.removing == nil)
    }

    @Test func aStopThatFailedSaysWhy() {
        #expect(HostStopFailure.dropped.words == "the connection dropped")
        #expect(HostStopFailure.stayedOffline(seconds: 20).words == "it stayed offline for 20 s")
        #expect(HostStopFailure.refused("the host refused: busy").words == "the host refused: busy")
    }

    @Test func aServerWithoutItsKeyOffersToSetUpGitAccess() {
        var detail = MachineDetail()
        detail.git = .noKey
        let row = Self.dev1.rows(detail).first { $0.label == "Git access" }
        #expect(row?.lines == [[MachineFactRow.Span("No key yet", .muted)]])
        #expect(row?.links == [MachineFactRow.Link("Set up git access…", .showKey("dev-1"))])
        let dev4 = MachineSummary(name: "dev-4", address: "deploy@dev-4", health: .attention(.setupUnfinished))
        #expect(dev4.rows(detail).first { $0.label == "Git access" }?.lines[0].first?.text == "No key yet")
    }

    /// The hostings are listed and checked on the setup card alone: the page shows the key and opens the card at it.
    @Test func aServerWithItsKeyShowsItWithoutItsHostings() {
        var detail = MachineDetail()
        detail.git = GitFacts(refused: ["github.com"])
        let row = Self.dev1.rows(detail).first { $0.label == "Git access" }
        #expect(row?.lines == [[MachineFactRow.Span("Key for this server")]])
        #expect(row?.links == [MachineFactRow.Link("Show key", .showKey("dev-1"))])
    }

    @Test func aProjectNotOpenIsDimmedWithoutItsWorkspacesAndCanBeRemoved() {
        var detail = MachineDetail()
        detail.projects = [
            MachineProject(name: "drakkar", path: "~/projects/drakkar", workspaces: 2, root: Self.drakkar),
            MachineProject(name: "sundial", path: "~/srv/sundial", workspaces: nil, root: Self.kitty),
        ]
        let row = Self.dev1.rows(detail).first { $0.label == "Projects" }
        #expect(
            row?.lines[1] == [
                MachineFactRow.Span("sundial", .faint, tip: "not open"),
                MachineFactRow.Span(" ~/srv/sundial", .faintMono),
            ]
        )
        #expect(row?.lineLinks[1] == MachineFactRow.Link("Remove…", .removeFrom(project: Self.kitty, machine: "dev-1")))
    }

    @Test func anOfflineServerTellsSinceWhenAndOffersReconnect() {
        var detail = MachineDetail()
        detail.lastError = "ssh: Operation timed out."
        detail.hostVersion = "0.1.0 (1842)"
        detail.asOf = "14:02"
        detail.sync = SyncFacts(connections: true, instructions: false, instructed: [.claude])
        let banner = Self.home.banner(detail)
        #expect(banner?.title == "No connection since 14:02")
        #expect(banner?.text.hasPrefix("ssh: Operation timed out. Drakkar retries") == true)
        #expect(banner?.action == MachineFactRow.Link("Reconnect", .reconnect("home")))
        #expect(banner?.text.hasSuffix("Agents on the server keep running.") == true)
        let rows = Self.home.rows(detail)
        #expect(rows.map(\.label) == ["Drakkar host", "Projects"])
        #expect(
            rows[0].lines == [
                [MachineFactRow.Span("0.1.0 (1842)", .muted), MachineFactRow.Span(" · as of 14:02", .muted)]
            ]
        )
    }

    /// A server whose host is replaced, offline or connecting again keeps its page as last known, its values muted
    /// and the address on its status line; only the status word changes.
    @Test func aServerNotConnectedKeepsItsPageAsLastKnown() {
        var detail = MachineDetail()
        detail.system = "Ubuntu 24.04.5 LTS"
        detail.architecture = "x86_64"
        detail.port = 22
        detail.hostVersion = "0.1.0 (1842)"
        detail.agents[.claude] = MachineAgentFacts(
            version: "2.1.96",
            signIn: SignInFacts(method: .account, account: "me@example.com")
        )
        detail.git = GitFacts()
        detail.commits = "Novak.J · deno@example.com"
        detail.projects = [MachineProject(name: "drakkar", path: "~/projects/drakkar", workspaces: 2)]
        let online = MachineSummary(name: "5.6.7.8", address: "root@5.6.7.8")
        let shown = online.rows(detail)
        #expect(shown.map(\.label) == ["Drakkar host", "Claude Code", "Git access", "Commits as", "Projects"])
        for health: MachineHealth in [.updating, .offline(since: "14:02"), .connecting] {
            let server = MachineSummary(name: "5.6.7.8", address: "root@5.6.7.8", health: health)
            var during = detail
            if health == .updating { during.updating = HostUpdate(from: "0.1.0", to: "0.2.0") }
            let rows = server.rows(during)
            #expect(rows.map(\.label) == shown.map(\.label), "\(health)")
            #expect(rows.map(\.links) == shown.map(\.links), "\(health)")
            #expect(rows.flatMap { $0.lines.joined() }.allSatisfy { [.muted, .mono].contains($0.look) }, "\(health)")
            let claude = rows.first { $0.label == "Claude Code" }
            #expect(
                claude?.lines.map { $0.map(\.text).joined() } == ["2.1.96", "Claude account · me@example.com"],
                "\(health)"
            )
            #expect(server.headline(during) == "\(health.word) · Ubuntu 24.04.5 LTS · x86_64 · root@5.6.7.8:22")
        }
    }

    @Test func linksAndSwitchesWorkOnlyWhileTheHostIsConnected() {
        let connected: [MachineHealth] = [
            .online, .attention(.noGitAccess), .attention(.setupUnfinished), .attention(.signInExpired([.codex])),
            .failed(.signInExpired([.claude])),
        ]
        let notConnected: [MachineHealth] = [
            .updating, .offline(since: "14:02"), .connecting, .failed(.host(MachineHostProblem("crashed"))),
        ]
        for health in connected {
            #expect(MachineSummary(name: "dev-1", address: "me@dev-1", health: health).takesActions, "\(health)")
        }
        for health in notConnected {
            #expect(!MachineSummary(name: "dev-1", address: "me@dev-1", health: health).takesActions, "\(health)")
        }
        #expect(Self.thisMac.takesActions)
    }

    @Test func anExpiredSignInIsTheBoxAndItsRowSaysSoWithoutALink() {
        let failed = MachineSummary(name: "dev-2", address: "me@dev-2", health: .failed(.signInExpired([.claude])))
        var detail = MachineDetail()
        detail.agents[.claude] = MachineAgentFacts(
            version: "2.1.96",
            signIn: SignInFacts(method: .account, account: "me@example.com", expiredOn: "6 Nov")
        )
        #expect(failed.banner(detail)?.title == "Claude sign-in expired on 6 Nov")
        #expect(failed.banner(detail)?.look == .error)
        let waiting = "Agents on the server wait until you sign in again; their sessions are kept."
        #expect(failed.banner(detail)?.text == waiting)
        #expect(failed.banner(detail)?.action == MachineFactRow.Link("Sign in again…", .signIn("dev-2", .claude)))
        let rows = failed.rows(detail)
        #expect(rows.map(\.label) == ["Claude Code"])
        #expect(
            rows.first?.lines == [
                [MachineFactRow.Span("2.1.96")], [MachineFactRow.Span("Sign-in expired on 6 Nov", .bad)],
            ]
        )
        #expect(rows.first?.links.isEmpty == true)
    }

    @Test(
        "One agent's expired sign-in is a red box naming who waits and who works; the machine itself is well",
        arguments: AgentKind.agents.filter { $0 != .claude }
    )
    func oneAgentsExpiredSignIn(agent: AgentKind) {
        let health = MachineHealth.attention(.signInExpired([agent]))
        #expect(health.isConnected && health.tone == .normal)
        let server = MachineSummary(name: "dev-1", address: "me@dev-1", health: health)
        #expect(server.takesActions)
        #expect(server.alert == "\(agent.displayName) sign-in expired")
        var detail = MachineDetail()
        detail.agents = [
            .claude: MachineAgentFacts(version: "2.1.96", signIn: SignInFacts(method: .account)),
            agent: MachineAgentFacts(version: "0.180.0", signIn: SignInFacts(method: .account, expiredOn: "6 Nov")),
        ]
        let banner = server.banner(detail)
        #expect(banner?.look == .error)
        #expect(banner?.title == "\(agent.displayName) sign-in expired on 6 Nov")
        #expect(
            banner?.text == "\(agent.displayName) agents on the server wait until you sign in again; their sessions "
                + "are kept. Claude agents keep working."
        )
        #expect(banner?.action == MachineFactRow.Link("Sign in again…", .signIn("dev-1", agent)))
        let rows = server.rows(detail)
        #expect(rows.first { $0.agent == .claude }?.links.map(\.title) == ["Change…"])
        let expired = rows.first { $0.agent == agent }
        #expect(expired?.lines.last == [MachineFactRow.Span("Sign-in expired on 6 Nov", .bad)])
        #expect(expired?.links.isEmpty == true)
    }

    @Test("An agent the server lacks has a row that installs it, once this Mac offers it", arguments: AgentKind.agents)
    func anAgentNotInstalled(agent: AgentKind) {
        var detail = MachineDetail()
        detail.agents[agent] = MachineAgentFacts(isMissing: true)
        #expect(!Self.dev1.rows(detail).contains { $0.agent == agent })
        detail.offeredAgents = [agent]
        let row = Self.dev1.rows(detail).first { $0.agent == agent }
        #expect(row?.label == agent.productName)
        #expect(row?.lines == [[MachineFactRow.Span("Not installed", .muted)]])
        #expect(row?.links == [MachineFactRow.Link("Install…", .installAgent("dev-1", agent))])
    }

    @Test("A host that fails says why and what to do in the red box; with what the server printed, a red line over it")
    func aHostFailureIsTheBox() {
        func banner(_ problem: MachineHostProblem) -> MachineBanner? {
            MachineSummary(name: "dev-1", address: "me@dev-1", health: .failed(.host(problem))).banner(MachineDetail())
        }
        let short = banner(MachineHostProblem("The server lacks gzip.", advice: "Install them on the server."))
        #expect(short?.look == .error)
        #expect(short?.title == "drakkar-host doesn't work on dev-1")
        #expect(short?.text == "The server lacks gzip. Agents there don't work. Install them on the server.")
        #expect(short?.action?.title == "Reconnect")
        #expect(
            banner(MachineHostProblem("drakkar-host refused: busy"))?.text.hasPrefix("drakkar-host refused: busy. ")
                == true
        )
        let output = banner(MachineHostProblem("Couldn't install drakkar-host", output: "tar: No space left on device"))
        #expect(output?.look == .output("tar: No space left on device"))
        #expect(output?.title == nil)
        #expect(output?.text == "Couldn't install drakkar-host on dev-1. Agents there don't work.")
        #expect(output?.action?.title == "Reconnect")
    }

    @Test func theListsTooltipTellsTheStatusInASentence() {
        var detail = MachineDetail()
        #expect(Self.dev1.tooltip(detail) == "Online")
        detail.connectedFor = "3 days"
        #expect(Self.dev1.tooltip(detail) == "Online · connected 3 days ago")
        #expect(Self.home.tooltip(detail) == "Offline since 14:02")
        let updating = MachineSummary(name: "dev-3", address: "me@dev-3", health: .updating)
        detail.updating = HostUpdate(from: "0.1.0", to: "0.1.1")
        #expect(updating.tooltip(detail) == "Updating Drakkar on the server to 0.1.1")
        let expired = MachineSummary(name: "dev-2", address: "me@dev-2", health: .failed(.signInExpired([.claude])))
        #expect(expired.tooltip(detail) == "Claude sign-in expired")
        detail.agents[.claude] = MachineAgentFacts(signIn: SignInFacts(method: .account, expiredOn: "3 Nov"))
        #expect(expired.tooltip(detail) == "Claude sign-in expired on 3 Nov")
        let noAccess = MachineSummary(name: "dev-5", address: "me@dev-5", health: .attention(.noGitAccess))
        #expect(noAccess.tooltip(detail) == "No git access")
    }

    @Test func anUpdateWithoutItsShareHasNoBar() {
        let updating = MachineSummary(name: "dev-3", address: "me@dev-3", health: .updating)
        var detail = MachineDetail()
        detail.updating = HostUpdate(from: "0.1.0", to: "0.2.0")
        let banner = updating.banner(detail)
        #expect(banner?.title == "Updating Drakkar on the server 0.1.0 → 0.2.0")
        #expect(banner?.text == "Agents keep running: the new version takes their sessions over.")
        #expect(banner?.share == nil)
    }

    @Test func anExpiredSignInWithoutItsDayStillHasItsBox() {
        let failed = MachineSummary(name: "dev-2", address: "me@dev-2", health: .failed(.signInExpired([.claude])))
        #expect(failed.banner(MachineDetail())?.title == "Claude sign-in expired")
    }

    @Test func theHostLineTellsUptimeAndAgentsAtWork() {
        var detail = MachineDetail()
        detail.hostVersion = "0.1.0 (1842)"
        detail.uptime = "3 days"
        detail.workingAgents = 2
        let row = Self.dev1.rows(detail)[0]
        #expect(row.lines[0].map(\.text).joined() == "0.1.0 (1842) · up 3 days · 2 agents working")
        detail.system = "Ubuntu 24.04"
        detail.architecture = "x86_64"
        detail.port = 22
        detail.fromSSHConfig = true
        #expect(
            Self.dev1.headline(detail) == "online · Ubuntu 24.04 · x86_64 · deploy@10.0.4.12:22 · from ~/.ssh/config"
        )
    }

    @Test func aTokenCloseToItsEndIsReplacedInYellow() {
        var detail = MachineDetail()
        detail.agents[.claude] = MachineAgentFacts(signIn: SignInFacts(method: .token, daysLeft: 12))
        let row = Self.dev1.rows(detail)[0]
        #expect(row.lines[0].contains(MachineFactRow.Span("expires in 12 days", .attention)))
        #expect(row.links.map(\.title) == ["Replace token…"])
    }

    @Test func aHostRestartingSaysSoAndOffersNoSecondRestart() {
        var detail = MachineDetail()
        detail.hostVersion = "0.1.0 (1842)"
        detail.uptime = "2 hours"
        detail.restarting = true
        let row = Self.dev1.rows(detail).first { $0.label == "Drakkar host" }
        #expect(row?.lines == [[MachineFactRow.Span("0.1.0 (1842)"), MachineFactRow.Span(" · restarting…", .muted)]])
        #expect(row?.links.map(\.title) == ["Logs"])
        detail.restarting = false
        let idle = Self.dev1.rows(detail).first { $0.label == "Drakkar host" }
        #expect(idle?.links.map(\.title) == ["Restart host", "Logs"])
    }

    @Test func anUnfinishedSetupSaysWhereItStoppedAndWhatIsNotDoneYet() {
        let dev4 = MachineSummary(name: "dev-4", address: "deploy@dev-4", health: .attention(.setupUnfinished))
        var detail = MachineDetail()
        detail.setupStep = .signIn(.claude)
        detail.hostVersion = "0.1.0 (1842)"
        detail.uptime = "2 hours"
        detail.agents[.claude] = MachineAgentFacts(version: "2.1.96")
        let banner = dev4.banner(detail)
        #expect(banner?.title == nil)
        #expect(
            banner?.text
                == "Setup stopped at Claude sign-in. Agents can't start on the server until it's done; what's set up "
                + "already stays."
        )
        #expect(banner?.action == MachineFactRow.Link("Continue setup…", .continueSetup("dev-4")))
        #expect(banner?.leads == true)
        let rows = dev4.rows(detail)
        #expect(rows.map(\.label) == ["Drakkar host", "Claude Code", "Git access", "Projects"])
        #expect(
            rows[1].lines == [[MachineFactRow.Span("2.1.96")], [MachineFactRow.Span("not signed in yet", .muted)]]
        )
        #expect(rows[2].lines == [[MachineFactRow.Span("not yet", .muted)]])
        #expect(rows[3].lines == [[MachineFactRow.Span("none yet", .muted)]])
        #expect(rows[1...].allSatisfy { $0.links.isEmpty })
        // Closed before the host was there: the host has no line, and Claude Code none of its own words.
        var early = MachineDetail()
        early.agents[.claude] = MachineAgentFacts()
        let bare = dev4.rows(early)
        #expect(bare.map(\.label) == ["Claude Code", "Git access", "Projects"])
        #expect(bare[0].lines == [[MachineFactRow.Span("not yet", .muted)]])
        #expect(bare[0].links.isEmpty)
    }

    @Test func eachProjectOfAServerHasRemove() {
        var detail = MachineDetail()
        detail.projects = [
            MachineProject(name: "drakkar", path: "~/projects/drakkar", workspaces: 2, root: Self.drakkar),
            MachineProject(name: "sundial", path: "~/srv/sundial", workspaces: 0, root: Self.kitty),
        ]
        let row = Self.dev1.rows(detail).first { $0.label == "Projects" }
        #expect(row?.lines[1] == [MachineFactRow.Span("sundial"), MachineFactRow.Span(" ~/srv/sundial", .mono)])
        #expect(
            row?.lineLinks == [
                MachineFactRow.Link("Remove…", .removeFrom(project: Self.drakkar, machine: "dev-1")),
                MachineFactRow.Link("Remove…", .removeFrom(project: Self.kitty, machine: "dev-1")),
            ]
        )
        #expect(row?.links.map(\.title) == ["Add a project…"])
    }

    @Test func aSetupCardNotEndedOnItsLastStepLeavesAOneLineStripToContinueIt() {
        func strip(_ detail: MachineDetail) -> MachineBanner? { Self.dev1.banner(detail) }
        var detail = MachineDetail()
        detail.git = .noKey
        #expect(strip(detail)?.text == "Setup not finished")
        #expect(strip(detail)?.title == nil && strip(detail)?.look == .plain && strip(detail)?.isStrip == true)
        #expect(strip(detail)?.action == MachineFactRow.Link("Continue setup…", .continueSetup("dev-1")))
        #expect(!Self.dev1.rows(detail).contains { $0.label == "Setup" })
        // What the server lacks is not asked for one by one: a project or git access does not change the strip.
        detail.projects = [MachineProject(name: "drakkar", path: "~/projects/drakkar", workspaces: 0)]
        detail.git = GitFacts(refused: ["github.com"])
        #expect(strip(detail)?.text == "Setup not finished")
        // The setup card ended on its last step: what it left undone was the user's choice.
        detail.projects = []
        detail.git = .noKey
        detail.setupCardDone = true
        #expect(strip(detail) == nil)
        let projects = Self.dev1.rows(detail).first { $0.label == "Projects" }
        #expect(projects?.lines == [[MachineFactRow.Span("none yet", .muted)]])
        #expect(projects?.links == [MachineFactRow.Link("Add a project…", .addProject("dev-1"))])
        // This Mac has no setup.
        #expect(Self.thisMac.banner(MachineDetail()) == nil)
    }

    @Test func theStripIsNotShownForAServerThatDoesNotAnswerOrIsStillSetUp() {
        var detail = MachineDetail()
        detail.git = .noKey
        let quiet: [MachineHealth] = [
            .offline(since: "14:02"), .connecting, .updating, .failed(.host(MachineHostProblem("crashed"))),
            .attention(.setupUnfinished),
        ]
        for health in quiet {
            let server = MachineSummary(name: "dev-1", address: "deploy@10.0.4.12", health: health)
            #expect(server.banner(detail)?.text != "Setup not finished", "\(health)")
        }
        let noAccess = MachineSummary(name: "dev-1", address: "deploy@10.0.4.12", health: .attention(.noGitAccess))
        #expect(noAccess.banner(detail)?.text == "Setup not finished")
        // Offline, a server with no project keeps its Projects line; its Add a project… waits for the server.
        #expect(Self.home.rows(detail).first { $0.label == "Projects" }?.lines == [[.init("none yet", .muted)]])
    }

    @Test func theHeadlineTellsStatusSystemAndAddress() {
        var detail = MachineDetail()
        detail.system = "Ubuntu 24.04"
        detail.architecture = "x86_64"
        detail.port = 22
        detail.fromSSHConfig = true
        #expect(
            Self.dev1.headline(detail) == "online · Ubuntu 24.04 · x86_64 · deploy@10.0.4.12:22 · from ~/.ssh/config"
        )
    }

    @Test func thisMacIsAlwaysOnAndTellsItsClaudeAndProjects() {
        var detail = MachineDetail()
        detail.system = "macOS 27"
        detail.architecture = "arm64"
        detail.hostVersion = "0.1.0 (1842)"
        detail.agents[.claude] = MachineAgentFacts(version: "2.1.89", ownPath: "~/.local/bin")
        detail.projects = (1...6).map { MachineProject(name: "p\($0)", path: "", workspaces: nil) }
        #expect(Self.thisMac.headline(detail) == "always on · macOS 27 · arm64")
        let rows = Self.thisMac.rows(detail)
        #expect(rows.map(\.label) == ["Drakkar", "Claude Code", "Projects"])
        #expect(rows[1].lines.map { $0.map(\.text).joined() } == ["yours · 2.1.89 in ~/.local/bin"])
        #expect(rows[2].lines.map { $0.map(\.text).joined() } == ["6 · Welcome lists them"])
    }
}

@MainActor
struct NewWorkspaceMachinesTests {
    static let mac = NewWorkspacePlace(
        machine: MachinesModelTests.thisMac,
        path: "~/Projects/drakkar",
        workspacesFolder: "~/.drakkar/worktrees/drakkar",
        branches: ["main", "feature/login"]
    )
    static let dev1 = NewWorkspacePlace(
        machine: MachinesModelTests.dev1,
        path: "~/projects/drakkar",
        workspacesFolder: "~/projects/drakkar/.worktrees",
        branches: ["main"],
        agents: [.claude]
    )
    static let home = NewWorkspacePlace(machine: MachinesModelTests.home, path: "~/drakkar", workspacesFolder: "~/w")

    @Test func aProjectOnOneMachineHasNoRowAndNamesItInTheSubtitle() {
        let machines = NewWorkspaceMachines(project: "drakkar", places: [Self.dev1], selected: nil)
        #expect(!machines.showsRow)
        #expect(machines.subtitle == "drakkar · dev-1")
        let two = NewWorkspaceMachines(project: "drakkar", places: [Self.mac, Self.dev1], selected: nil)
        #expect(two.showsRow)
        #expect(two.subtitle == "drakkar")
    }

    @Test func anOfflineMachineIsNeitherPreselectedNorPicked() {
        let machines = NewWorkspaceMachines(project: "drakkar", places: [Self.mac, Self.home], selected: "home")
        #expect(machines.selected == "This Mac")
        machines.select("home")
        #expect(machines.selected == "This Mac")
    }

    @Test func aBranchOnlyOnAnotherMachineIsTold() {
        let machines = NewWorkspaceMachines(
            project: "drakkar",
            places: [Self.mac, Self.dev1],
            selected: "dev-1",
            originBranches: ["main"]
        )
        #expect(machines.onlyElsewhere("feature/login") == "This Mac")
        #expect(machines.onlyElsewhere("main") == nil)
        #expect(machines.originRef(of: "feature/login") == nil)
        #expect(machines.originRef(of: "main") == "origin/main")
        machines.select("This Mac")
        #expect(machines.onlyElsewhere("feature/login") == nil)
    }
}
