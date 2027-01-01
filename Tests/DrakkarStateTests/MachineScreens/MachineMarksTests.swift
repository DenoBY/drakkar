import DrakkarModel
import DrakkarState
import Foundation
import Testing

@MainActor
struct MachineMarksTests {
    static let thisMac = MachineSummary(name: "This Mac", address: "MacBook Pro", kind: .thisMac)
    static let dev1 = MachineSummary(name: "dev-1", address: "deploy@10.0.4.12")
    static let home = MachineSummary(name: "home", address: "me@home", health: .offline(since: "14:02"))
    static let dev2 = MachineSummary(name: "dev-2", address: "me@dev-2", health: .failed(.signInExpired([.claude])))

    func marks(servers: [MachineSummary] = [dev1, home, dev2]) -> MachineMarks {
        MachineMarks(machines: MachinesModel(thisMac: Self.thisMac, servers: servers))
    }

    /// A bell that tells no stack.
    static func bell(_ machines: MachinesModel) -> MachineBell {
        MachineBell(machines: machines, onRowBegan: { _ in nil }, onRowGone: { _ in })
    }

    @Test func aServersThingHasItsLabelAndThisMacsNone() {
        let marks = marks()
        marks.places[.workspace("/w/ring")] = "dev-1"
        marks.places[.workspace("/w/fix")] = "This Mac"
        #expect(marks.machine(of: .workspace("/w/ring")) == Self.dev1)
        #expect(marks.machine(of: .workspace("/w/fix")) == nil)
        #expect(marks.machine(of: .workspace("/w/other")) == nil)
        #expect(marks.machineName(of: .workspace("/w/other")) == "This Mac")
        let alone = self.marks(servers: [])
        alone.places[.session("s1")] = "dev-1"
        #expect(alone.machine(of: .session("s1")) == nil)
    }

    @Test func aPlaceIsOfflineOnlyWhileItsServerDoesNotAnswer() {
        let marks = marks()
        marks.places[.branch("/home/me/sundial")] = "home"
        marks.places[.branch("/srv/drakkar")] = "dev-1"
        marks.places[.branch("/Users/me/drakkar")] = "This Mac"
        #expect(marks.offline(place: "/home/me/sundial") == OfflineMachine(name: "home", since: "14:02"))
        #expect(marks.offline(place: "/srv/drakkar") == nil)
        #expect(marks.offline(place: "/Users/me/drakkar") == nil)
        #expect(marks.offline(place: "/nowhere") == nil)
    }

    @Test func aProjectSaysLoadingOnlyForItsOwnPlacesWhoseSessionsAreOnTheirWay() {
        let marks = marks()
        marks.places[.branch("/srv/drakkar")] = "dev-1"
        marks.places[.branch("/srv/sundial")] = "dev-1"
        marks.loadingSessions = [.branch("/srv/sundial")]
        // Another project's place on the same server loads: this one's listed already.
        #expect(marks.sessionsLoading(atPlaces: ["/Users/me/drakkar", "/srv/drakkar"]).isEmpty)
        #expect(marks.sessionsLoading(atPlaces: ["/Users/me/sundial", "/srv/sundial"]) == ["dev-1"])
    }

    @Test func aLinkShowsForEveryCopyOfAServersPlaceAndNoneOfThisMacs() {
        let marks = marks()
        marks.links["dev-1"] = .reconnecting
        marks.places[.branch("/srv/primrose")] = "dev-1"
        marks.places[.workspace("/srv/primrose-ws/ring")] = "dev-1"
        marks.places[.workspace("/w/fix")] = "This Mac"
        // The place's main checkout, its workspace, and an agent's copy no list marks: all on dev-1.
        for copy in ["/srv/primrose", "/srv/primrose-ws/ring", "/srv/primrose/.claude/worktrees/a1"] {
            #expect(marks.link(ofCopy: copy, place: "/srv/primrose", onServer: true, running: .claude) == .reconnecting)
            #expect(marks.machine(ofCopy: copy, place: "/srv/primrose", onServer: true) == Self.dev1)
        }
        // A workspace moved to a server is marked there, whatever place lists it.
        #expect(
            marks.link(
                ofCopy: "/srv/primrose-ws/ring",
                place: "/Users/me/primrose",
                onServer: false,
                running: .claude
            ) == .reconnecting
        )
        #expect(
            marks.link(ofCopy: "/Users/me/primrose", place: "/Users/me/primrose", onServer: false, running: .claude)
                == nil
        )
        #expect(marks.link(ofCopy: "/w/fix", place: "/w", onServer: false, running: .claude) == nil)
        marks.links["dev-1"] = nil
        #expect(marks.link(ofCopy: "/srv/primrose", place: "/srv/primrose", onServer: true, running: .claude) == nil)
    }

    @Test(
        "An expired sign-in shows only in the panes of its own agent; any other link in every pane",
        arguments: AgentKind.agents.filter { $0 != .claude }
    )
    func anExpiredSignInIsItsAgentsOwn(agent: AgentKind) {
        #expect(PaneLink.signInExpired([agent]).of(.claude) == nil)
        #expect(PaneLink.signInExpired([agent]).of(.shell) == nil)
        #expect(PaneLink.signInExpired([.claude, agent]).of(agent) == .signInExpired([agent]))
        #expect(PaneLink.reconnecting.of(.shell) == .reconnecting)
        let marks = marks()
        marks.links["dev-1"] = .signInExpired([agent])
        marks.places[.branch("/srv/primrose")] = "dev-1"
        func link(running kind: AgentKind) -> PaneLink? {
            marks.link(ofCopy: "/srv/primrose", place: "/srv/primrose", onServer: true, running: kind)
        }
        #expect(link(running: agent) == .signInExpired([agent]))
        #expect(link(running: .claude) == nil)
    }

    @Test func theBannersNameEachMachineOnceOfflineFirst() {
        let marks = marks()
        marks.places[.workspace("/a")] = "dev-2"
        marks.places[.workspace("/b")] = "home"
        marks.places[.workspace("/c")] = "home"
        marks.places[.workspace("/d")] = "dev-1"
        let banners = marks.banners(for: ["/a", "/b", "/c", "/d"].map { .workspace($0) })
        #expect(banners.map(\.machine) == ["home", "dev-2"])
        #expect(banners[0].text == "No connection to home since 14:02")
        #expect(banners[0].request == .reconnect("home"))
        #expect(banners[1].action == "Sign in…")
        #expect(banners[1].request == .signIn("dev-2", .claude))
        #expect(marks.isOffline(.workspace("/b")))
        #expect(!marks.isOffline(.workspace("/a")))
    }

    @Test func theMachineFilterShowsOnlyOverSeveralMachinesWithTheirCounts() {
        let marks = marks()
        let things: [MarkedThing] = ["s1", "s2", "s3", "s4"].map { .session($0) }
        #expect(marks.filterChoices(for: things).isEmpty)
        marks.places[.session("s2")] = "dev-1"
        marks.places[.session("s3")] = "home"
        let choices = marks.filterChoices(for: things)
        #expect(choices.map(\.machine.name) == ["This Mac", "dev-1", "home"])
        #expect(choices.map(\.count) == [2, 1, 1])
        #expect(choices[2].detail == "1 · offline")
        #expect(marks.passes(.session("s2"), filter: "dev-1"))
        #expect(!marks.passes(.session("s1"), filter: "dev-1"))
        #expect(marks.passes(.session("s1"), filter: "This Mac"))
        #expect(marks.passes(.session("s1"), filter: nil))
    }

    @Test func aLinkSaysItsStateInTheStripAndTheRow() {
        #expect(PaneLink.reconnecting.isQuiet)
        #expect(!PaneLink.lost(at: "03:12").isQuiet)
        #expect(PaneLink.lost(at: "03:12").strip(on: "dev-1").title == "dev-1 restarted at 03:12.")
        #expect(PaneLink.detached(since: "14:20").strip(on: "dev-1").title == "Detached: dev-1 is offline since 14:20.")
        #expect(PaneLink.reconnecting.rowNote(after: "working") == "working · reconnecting")
        #expect(PaneLink.detached(since: "14:20").rowNote(after: "working") == "was working")
        #expect(PaneLink.signInExpired([.claude]).rowNote(after: "working") == "sign-in expired")
        #expect(PaneLink.reconnecting.strip(on: "dev-1", isAgent: false).note == "The shell keeps running there.")
        #expect(
            PaneLink.detached(since: "14:20").strip(on: "dev-1", isAgent: false).note
                == "The shell keeps running there; the pane catches up when it's back."
        )
        #expect(PaneLink.updating.strip(on: "dev-1", isAgent: false).note == "The shell keeps running.")
        #expect(MoveMark(target: "dev-1", share: 0.62).note == "moving to dev-1 · 62%")
        #expect(MoveMark(target: "dev-1", isWaiting: true).note == "moving to dev-1 · waiting for dev-1")
    }

    @Test func aServerWithANewerDrakkarSaysSoInTheStripAndTheBell() {
        let newer = NewerServer(server: "0.13.0", mac: "0.12.1")
        let link = PaneLink.serverIsNewer(newer)
        #expect(!link.isQuiet)
        #expect(link.strip(on: "dev-1").title == "dev-1 runs Drakkar 0.13.0.")
        #expect(link.strip(on: "dev-1").note == "This Mac has 0.12.1. Update Drakkar on this Mac to use it.")
        #expect(link.rowNote(after: "working") == "update Drakkar")
        let health = MachineHealth.failed(.serverIsNewer(newer))
        #expect(ScratchMachineModel.link(whileRunningOn: health) == link)
        let server = MachineSummary(name: "dev-1", address: "me@dev-1", health: health)
        let row = Self.bell(MachinesModel(thisMac: Self.thisMac, servers: [server])).rows.first
        #expect(row?.kind == .problem && row?.title == "Newer Drakkar on dev-1")
        #expect(
            row?.text
                == "This server runs Drakkar 0.13.0, and this Mac has 0.12.1. Update Drakkar on this Mac to use it."
        )
        #expect(row?.link == "Update Drakkar…" && row?.request == .updateDrakkar)
    }

    @Test func moveToListsTheOtherMachinesAnOfflineOneGreyed() {
        let targets = MoveTarget.targets(
            of: "drakkar",
            from: "This Mac",
            machines: [Self.thisMac, Self.dev1, Self.home],
            places: ["dev-1": "~/projects/drakkar"]
        )
        #expect(targets.map(\.machine.name) == ["dev-1", "home"])
        #expect(targets[0].note == "~/projects/drakkar")
        #expect(targets[0].isEnabled)
        #expect(targets[1].note == "offline since 14:02")
        #expect(!targets[1].isEnabled)
        let noPlace = MoveTarget.targets(of: "drakkar", from: "dev-1", machines: [Self.thisMac], places: [:])
        #expect(noPlace.first?.note == "no drakkar yet")
    }

    @Test(arguments: [MachineHealth.updating, .failed(.reinstalled)])
    func noWorkspaceMovesToAHostOfAnotherBuild(health: MachineHealth) {
        var machine = Self.dev1
        machine.health = health
        let target = MoveTarget.targets(of: "drakkar", from: "This Mac", machines: [machine], places: [:]).first
        #expect(target?.isEnabled == false)
        #expect(target?.note == health.word)
    }

    @Test func welcomeCountsAGroupsProjectsOnTheMachineFolded() {
        let machines = MachinesModel(
            thisMac: Self.thisMac,
            servers: [Self.dev1],
            places: [URL(filePath: "/p/a"): [MachinePlace(machine: Self.dev1, path: "~/a")]]
        )
        let projects: [(root: URL, group: String?)] = [
            (URL(filePath: "/p/a"), "Clients"), (URL(filePath: "/p/b"), "Clients"), (URL(filePath: "/p/c"), nil),
        ]
        #expect(machines.welcomeCount(ofGroup: "Clients", in: projects) == 2)
        machines.filterWelcome(by: "dev-1")
        #expect(machines.welcomeCount(ofGroup: "Clients", in: projects) == 1)
        #expect(machines.welcomeCount(ofGroup: "Other", in: projects) == 0)
    }

    @Test func theBellPinsAFailedMachineAndCountsWhatHappenedWithoutThisMac() {
        let attention = MachineSummary(name: "dev-3", address: "me@dev-3", health: .attention(.noGitAccess))
        let bell = Self.bell(MachinesModel(thisMac: Self.thisMac, servers: [attention, Self.dev2]))
        #expect(bell.rows.map(\.machine) == ["dev-2", "dev-3"])
        #expect(bell.rows.map(\.kind) == [.problem, .attention])
        #expect(bell.hasProblem)
        #expect(bell.problemTitles == ["Claude sign-in expired on dev-2"])
        #expect(bell.request(of: bell.rows[0]) == .signIn("dev-2", .claude))
        #expect(bell.request(of: bell.rows[1]) == .showKey("dev-3"))
        // The yellow row counts until the history shows it.
        #expect(bell.missed == 1)
        let away = AwaySummary(since: "23:40", events: 12, waiting: 2, machines: ["dev-1", "dev-3"])
        bell.cameBack(away)
        #expect(bell.missed == 2)
        bell.opened()
        #expect(bell.missed == 0)
        #expect(away.text == "12 events on dev-1, dev-3 since 23:40 · 2 agents wait for an answer")
        #expect(away.systemNotification.body == "12 events on your servers; 2 agents wait for an answer.")
        let quiet = AwaySummary(since: "23:40", events: 1, waiting: 0, machines: ["dev-1"])
        #expect(quiet.systemNotification.body == "1 event on your servers.")
    }

    @Test func theBellAndTheBannersGoByTheReasonNotByItsWords() {
        let servers = [
            MachineSummary(
                name: "a",
                address: "me@a",
                health: .attention(.signInExpiring(.claude, days: 1, method: .token))
            ),
            MachineSummary(
                name: "b",
                address: "me@b",
                health: .attention(.signInExpiring(.claude, days: 2, method: .account))
            ),
            MachineSummary(name: "c", address: "me@c", health: .attention(.lowDisk)),
            // A host failure whose words name a sign-in is still not a sign-in.
            MachineSummary(
                name: "d",
                address: "me@d",
                health: .failed(.host(MachineHostProblem("sign-in of ssh refused")))
            ),
        ]
        let machines = MachinesModel(thisMac: Self.thisMac, servers: servers)
        let bell = Self.bell(machines)
        #expect(bell.rows.map(\.machine) == ["d", "a", "b", "c"])
        #expect(
            bell.rows.map(\.title)[1...2] == [
                "Claude sign-in on a expires in 1 day", "Claude sign-in on b expires in 2 days",
            ]
        )
        #expect(bell.rows.map(\.text)[1...2] == ["a · setup-token", "b · Claude account"])
        #expect(bell.rows.map(bell.request(of:)) == [nil, .signIn("a", .claude), .signIn("b", .claude), nil])
        #expect(
            servers.map(\.health.word) == [
                "setup-token expires in 1 day", "sign-in expires in 2 days", "low on disk space",
                "sign-in of ssh refused",
            ]
        )
        let marks = MachineMarks(machines: machines)
        marks.places = [.workspace("/w/d"): "d"]
        #expect(marks.banners(for: [.workspace("/w/d")]).isEmpty)
    }

    @Test func theBellTellsEachRowOnceAsItBeginsAndTakesItBackWhenItGoes() {
        var dev3 = MachineSummary(name: "dev-3", address: "me@dev-3", health: .attention(.noGitAccess))
        let unfinished = MachineSummary(name: "dev-4", address: "me@dev-4", health: .attention(.setupUnfinished))
        let machines = MachinesModel(thisMac: Self.thisMac, servers: [dev3, Self.dev2, unfinished])
        var detail = MachineDetail()
        detail.git = GitFacts(refused: ["github.com"])
        machines.details["dev-3"] = detail
        var told: [String] = []
        var gone: [UUID] = []
        let bell = MachineBell(
            machines: machines,
            onRowBegan: { row in
                told.append(row.key)
                return UUID()
            },
            onRowGone: { gone.append($0) }
        )
        let start = Date(timeIntervalSince1970: 1_000)
        bell.noteRows(now: start)
        // A setup closed unfinished is a row, but no news.
        #expect(Set(told) == ["dev-2:signIn", "dev-3:git"])
        #expect(bell.rows.first { $0.machine == "dev-3" }?.text == "dev-3 · github.com: push and clone fail")
        #expect(bell.began["dev-3:git"] == start)
        bell.noteRows(now: start.addingTimeInterval(60))
        #expect(told.count == 2)
        // Out of touch for a while, its trouble is neither gone nor new once it is back.
        dev3.health = .connecting
        machines.servers = [dev3, Self.dev2, unfinished]
        bell.noteRows(now: start.addingTimeInterval(120))
        #expect(gone.isEmpty)
        #expect(bell.began["dev-3:git"] == start)
        dev3.health = .online
        machines.servers = [dev3, Self.dev2, unfinished]
        bell.noteRows(now: start.addingTimeInterval(180))
        #expect(gone.count == 1)
        #expect(bell.began["dev-3:git"] == nil)
    }

    @Test func theTokenRowSaysUntilWhen() {
        let dev3 = MachineSummary(
            name: "dev-3",
            address: "me@dev-3",
            health: .attention(.signInExpiring(.claude, days: 3, method: .token))
        )
        let machines = MachinesModel(thisMac: Self.thisMac, servers: [dev3])
        var detail = MachineDetail()
        detail.agents[.claude] = MachineAgentFacts(signIn: SignInFacts(method: .token, until: "11 Nov"))
        machines.details["dev-3"] = detail
        #expect(Self.bell(machines).rows.map(\.text) == ["dev-3 · setup-token, until 11 Nov"])
    }

    @Test func theAwakeLineSaysWhyThisMacIsKeptAwake() {
        #expect(AwakeNow(holding: true, agents: 2).line == "Now: keeping this Mac awake — 2 agents working here.")
        #expect(
            AwakeNow(holding: true, agents: 1, runs: 1).line
                == "Now: keeping this Mac awake — 1 agent working and 1 automation run going here."
        )
        #expect(
            AwakeNow(holding: true, agents: 0, waiting: 1).line
                == "Now: keeping this Mac awake — 1 agent waiting for you here."
        )
        #expect(
            AwakeNow(holding: true, agents: 2, runs: 1, waiting: 1).line
                == "Now: keeping this Mac awake — 2 agents working, 1 agent waiting for you and 1 automation run "
                + "going here."
        )
        #expect(AwakeNow(holding: false, agents: 0).line == "Now: nothing works on this Mac.")
        let onBattery = AwakeNow(holding: false, agents: 2, hasBattery: true, sleepsOnBattery: true)
        #expect(onBattery.line == "Now: on battery, this Mac may sleep — 2 agents working here.")
        #expect(!onBattery.isKeeping)
        #expect(
            AwakeNow(holding: false, agents: 0, waiting: 1, hasBattery: true, sleepsOnBattery: true).line
                == "Now: on battery, this Mac may sleep — 1 agent waiting for you here."
        )
        #expect(
            AwakeNow(holding: false, agents: 0, hasBattery: true, sleepsOnBattery: true).line
                == "Now: nothing works on this Mac."
        )
        #expect(
            AwakeNow(holding: false, agents: 0, serverAgents: [("dev-1", 3)]).line
                == "Now: nothing works on this Mac. 3 agents work on dev-1; they don't need this Mac awake."
        )
        #expect(AwakeNow(holding: true, agents: 2).isKeeping)
        #expect(!AwakeNow(holding: true, agents: 0).isKeeping)
        #expect(
            AwakeNow(holding: true, agents: 0, lid: .staysAwake).hint.hasSuffix(
                "With the lid closed it stays awake too, while a display and power are connected."
            )
        )
    }

    @Test(
        "The hint says what the lid does: a MacBook's sleeps unless a display and power keep it awake; no lid, no word"
    )
    func theAwakeHintTellsTheLid() {
        func hint(_ lid: AwakeNow.Lid) -> String { AwakeNow(holding: false, agents: 0, lid: lid).hint }
        let counts =
            "Counts agents and automation runs on this Mac; agents on servers don't need it. The display can "
            + "still turn off."
        #expect(hint(.sleeps) == counts + " Closing the lid still puts it to sleep.")
        #expect(hint(.noLid) == counts)
        #expect(
            hint(.unknown) == counts + " Closing the lid puts it to sleep unless a display and power are connected."
        )
    }

    @Test func theSyncLineMarksAnOfflineMachine() {
        let sync = ConnectionsSyncFacts(targets: [.init("dev-1"), .init("home", offlineSince: "14:02")])
        #expect(sync.isShown)
        #expect(sync.parts.map(\.text).joined() == "Synced to dev-1, home (offline)")
        #expect(sync.parts.filter(\.isMuted).map(\.text) == [" (offline)"])
        #expect(sync.tip == "home: offline since 14:02 — gets the changes when it connects")
        #expect(!ConnectionsSyncFacts(targets: []).isShown)
    }

    @Test func theStripSaysWhyAndWhenOrThatTheUsersReconnectRuns() {
        let next = Date(timeIntervalSince1970: 1_000)
        var home = Self.home
        home.retry = MachineRetry(reason: "home doesn't answer", triedAt: "22:58", nextAt: next, host: "home")
        func banner(_ machine: MachineSummary) -> MachineProblem? {
            let shown = marks(servers: [Self.dev1, machine])
            shown.places[.workspace("/b")] = "home"
            return shown.banners(for: [.workspace("/b")]).first
        }
        let offline = banner(home)
        #expect(offline?.kind == .offline)
        #expect(offline?.text == "No connection to home since 14:02")
        #expect(offline?.action == "Reconnect")
        #expect(offline?.detail(now: next - 24) == ["home doesn't answer", "Tried 22:58 · next try in 24 s"])
        // Drakkar's own attempt keeps the strip and says it tries.
        home.retry?.attempt = .automatic
        home.retry?.nextAt = nil
        #expect(banner(home)?.kind == .offline)
        #expect(banner(home)?.detail(now: next) == ["home doesn't answer", "Trying now…"])
        // The user's: a spinner's words, what it waits for, no link.
        home.retry?.attempt = .user
        let reconnecting = banner(home)
        #expect(reconnecting?.kind == .reconnecting)
        #expect(reconnecting?.text == "Reconnecting to home…")
        #expect(reconnecting?.action == nil)
        #expect(reconnecting?.detail(now: next) == ["Waiting for home, up to 15 s"])
        #expect(reconnecting?.isOffline == true)
        let place = marks(servers: [Self.dev1, home])
        place.places[.branch("/home/me/sundial")] = "home"
        #expect(place.offline(place: "/home/me/sundial")?.lead == "Reconnecting to home…")
    }
}
