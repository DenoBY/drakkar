import DrakkarState
import Foundation
import Testing

/// Records what the sheets ask of the machines.
@MainActor
private final class Recorder: WorkspaceMoving, AutomationMoving, PlaceAdding, RemoteFolderBrowsing {
    var asked: [String] = []

    func move(stopAgent: Bool, runSetup: Bool) { asked.append("move stop:\(stopAgent) setup:\(runSetup)") }
    func move() { asked.append("move") }
    func cancel() { asked.append("cancel") }
    func retry() { asked.append("retry") }
    func resolve(_ blocker: MoveBlocker) { asked.append("resolve") }
    func addOtherWays() { asked.append("other ways") }
    func add(_ way: AddWay, at path: String) { asked.append("add \(way) \(path)") }
    func chooseFolder() { asked.append("choose") }
    func check(folder: String) { asked.append("check \(folder)") }
    func setUpGitAccess() { asked.append("git access") }
    func initializeGit() { asked.append("git init") }
    func list(_ path: String, on machine: String) { asked.append("list \(path) on \(machine)") }
    func open(_ path: String, on machine: String, separately: Bool) {
        asked.append("open \(path) on \(machine)" + (separately ? " separately" : ""))
    }
    func addAsPlace(of match: OriginMatch, _ path: String, on machine: String) {
        asked.append("place \(match.project) \(path) on \(machine)")
    }
    func reconnect(_ machine: String) { asked.append("reconnect \(machine)") }
    func home(of machine: String) -> String? { "/home/deploy" }
}

/// Counts how often a sheet took its card down.
@MainActor
private final class CardSpy: MachineCardShown {
    var closes = 0

    func close() { closes += 1 }
}

/// Moves of automations Where to run asks for, measured at once; with `runs`, refused while a run goes on.
@MainActor
private final class AutomationMoves: AutomationMachinesDelegate {
    var runs = false

    func setKey(of connection: String, on machine: String) {}

    func move(_ slug: String, named name: String, to machine: String, closed: @escaping () -> Void)
        -> MoveAutomationModel?
    {
        MoveAutomationModel(
            facts: AutomationMoveFacts(automation: name, from: "This Mac", to: machine),
            mover: Recorder(),
            closed: closed
        )
    }

    func refusal(of slug: String, named name: String) -> AutomationMoveProblem? {
        runs ? .runsNow(slug, name: name) : nil
    }
}

/// Records what the Scratch window's button asks.
@MainActor
private final class ScratchRequests: ScratchMachineDelegate {
    var asked: [ScratchMachineRequest] = []

    func perform(_ request: ScratchMachineRequest) { asked.append(request) }
}

@MainActor
struct MachineSheetsTests {
    private func facts(_ change: (inout MoveFacts) -> Void = { _ in }) -> MoveFacts {
        var facts = MoveFacts(
            workspace: "fix-reattach",
            project: "drakkar",
            from: "This Mac",
            to: "dev-1",
            branch: "fix"
        )
        facts.commitsNotInOrigin = 3
        facts.uncommitted = 4
        facts.untracked = 2
        facts.agentTabs = 2
        facts.copyFiles = [".env"]
        facts.setup = "uv sync"
        facts.size = "3.5 MB"
        change(&facts)
        return facts
    }

    @Test func moveShowsWhatMovesAndTheStepsItTakesItselfFirst() {
        let plain = MoveWorkspaceModel(facts: facts(), mover: Recorder()) {}.sheet
        #expect(plain.lines.map(\.title) == ["Branch fix", "Uncommitted changes", "Agent tabs · reopen on dev-1"])
        #expect(plain.primary?.title == "Move to dev-1")
        #expect(plain.warnings == ["Copy files `.env` go as they are — with any secrets in them."])
        #expect(plain.check?.title == "Run setup on dev-1: `uv sync`")
        let working = MoveWorkspaceModel(facts: facts { $0.agentWorking = true }, mover: Recorder()) {}.sheet
        #expect(working.lines.first?.title == "Stop the agent")
        #expect(working.primary?.title == "Stop and move")
        #expect(working.hints.first == KeyHint("↵", "stop and move"))
        let noPlace = MoveWorkspaceModel(facts: facts { $0.needsPlace = true }, mover: Recorder()) {}.sheet
        #expect(noPlace.lines.first?.title == "Clone drakkar to dev-1")
        #expect(noPlace.primary?.title == "Add drakkar and move")
        #expect(noPlace.link == "Other ways to add drakkar…")
    }

    @Test func aBlockerOnlyTheUserSolvesTurnsMoveOff() {
        let recorder = Recorder()
        let model = MoveWorkspaceModel(
            facts: facts { $0.blocker = .noSpace(free: "80 MB", needed: "1.2 GB") },
            mover: recorder
        ) {}
        #expect(model.sheet.blocker?.text == "dev-1 has 80 MB free; the move needs about 1.2 GB.")
        #expect(model.sheet.primary?.isEnabled == false)
        model.press(.confirm)
        #expect(model.stage == .review)
        model.press(.blockerLink)
        // Room freed meanwhile: the blocker goes by itself.
        model.update(facts())
        #expect(model.sheet.primary?.isEnabled == true)
        #expect(recorder.asked == ["resolve"])
    }

    @Test func aTargetNotSignedInBlocksTheMoveWithItsWayIn() {
        let recorder = Recorder()
        let server = MoveWorkspaceModel(facts: facts { $0.blocker = .signedOut(.claude) }, mover: recorder) {}
        #expect(
            server.sheet.blocker
                == MoveSheet.Blocker(
                    text: "Claude isn't signed in on dev-1: the agent can't go on there.",
                    link: "Sign in again…"
                )
        )
        #expect(server.sheet.primary?.isEnabled == false)
        let here = MoveWorkspaceModel(
            facts: facts {
                $0.to = "This Mac"
                $0.blocker = .signedOutHere(.claude)
            },
            mover: recorder
        ) {}
        #expect(
            here.sheet.blocker
                == MoveSheet.Blocker(
                    text: "Claude isn't signed in on This Mac: the agent can't go on there.",
                    link: "Retry",
                    command: "claude /login"
                )
        )
        #expect(here.sheet.primary?.isEnabled == false)
        here.press(.blockerLink)
        #expect(recorder.asked == ["resolve"])
    }

    @Test func theStepsGoInOrderAndOnlyThoseItNeeds() {
        let recorder = Recorder()
        let model = MoveWorkspaceModel(
            facts: facts { $0.agentUpdate = VersionChange(agent: .claude, from: "2.1.94", to: "2.1.96") },
            mover: recorder
        ) {}
        model.press(.toggleCheck)
        #expect(!model.steps.contains(.setup))
        model.press(.toggleCheck)
        model.press(.confirm)
        #expect(recorder.asked == ["move stop:false setup:true"])
        #expect(model.steps == [.updateAgent, .send, .importing, .verify, .switchOver, .cleanUp, .setup])
        model.started(.send, share: 0.6)
        #expect(model.sheet.steps.map(\.progress)[0] == .done)
        #expect(model.sheet.steps[0].detail == "2.1.94 → 2.1.96")
        #expect(model.sheet.footnote == "Cancel works until Switch")
        model.lost(at: 62)
        #expect(model.sheet.steps[1].title == "Send to dev-1 — connection lost at 62%")
        #expect(model.sheet.note == "The move continues from 62% when dev-1 is back. Nothing changed on This Mac.")
        // From Switch on nothing is taken back, Esc included: the target may take the workspace any moment.
        let card = CardSpy()
        model.card = card
        func expectNoCancel() {
            #expect(model.sheet.buttons.first?.isEnabled == false)
            #expect(model.sheet.footnote == nil)
            model.press(.cancel)
            #expect(card.closes == 0)
            #expect(!recorder.asked.contains("cancel"))
        }
        model.started(.switchOver)
        expectNoCancel()
        model.finished(.switchOver)
        expectNoCancel()
    }

    @Test func aFailureShowsOnlyTheStepsItReachedAndWhatStays() {
        let recorder = Recorder()
        let model = MoveWorkspaceModel(facts: facts(), mover: recorder) {}
        model.press(.confirm)
        model.finished(.send)
        model.finished(.importing)
        model.failed(.verify, reason: "src/daemon/conn.py changed during the move.")
        let sheet = model.sheet
        #expect(sheet.steps.map(\.title) == ["Send to dev-1", "Import on dev-1", "Verify"])
        #expect(sheet.problem?.after == "Nothing moved: fix-reattach stays on This Mac, its tabs reopen here.")
        #expect(sheet.primary?.title == "Try again")
        model.press(.retry)
        #expect(model.stage == .moving)
        #expect(recorder.asked.last == "retry")
    }

    @Test func aBranchSaysWhetherOriginHasIt() {
        func detail(_ change: (inout MoveFacts) -> Void) -> String? {
            MoveWorkspaceModel(facts: facts(change), mover: Recorder()) {}.sheet.lines.first?.detail
        }
        #expect(detail { _ in } == "3 commits not in origin")
        #expect(detail { $0.commitsNotInOrigin = 0 } == "in origin")
        #expect(detail { ($0.commitsNotInOrigin, $0.isPushed) = (0, false) } == "not pushed")
        #expect(detail { ($0.commitsNotInOrigin, $0.isPushed) = (1, false) } == "1 commit not in origin")
    }

    @Test func aSetupThatFailedAfterTheMoveShowsBesideTheMovedNote() {
        let model = MoveWorkspaceModel(facts: facts(), mover: Recorder()) {}
        model.press(.confirm)
        model.moved()
        #expect(model.sheet.note?.hasSuffix("Setup ran: uv sync.") == true)
        model.setupFailed()
        let sheet = model.sheet
        #expect(sheet.steps.last?.progress == .failed(""))
        #expect(sheet.note?.hasPrefix("fix-reattach moved to dev-1.") == true)
        #expect(sheet.note?.contains("Setup ran") == false)
        #expect(sheet.primary?.title == "Close")
        model.setupNotRun()
        #expect(model.sheet.steps.last?.progress == .waiting)
        #expect(model.sheet.note?.contains("Setup ran") == false)
    }

    @Test func aSetupThatWaitsForTheAnswerOnTheTargetShowsOnlyTheSteps() {
        let model = MoveWorkspaceModel(facts: facts(), mover: Recorder()) {}
        model.press(.confirm)
        model.moved()
        model.setupWaits()
        let sheet = model.sheet
        #expect(sheet.steps.last?.title == "Setup waits for your answer on dev-1")
        #expect(sheet.steps.last?.progress == .asking)
        // The way on is the question in the window there; the moved note comes back with its answer.
        #expect(sheet.note == nil)
        #expect(sheet.buttons.map(\.title) == ["Close"])
        model.setupPassed()
        #expect(model.sheet.note?.hasSuffix("Setup ran: uv sync.") == true)
    }

    @Test func aMoveWhoseSourceKeptItsCopySaysWhatIsOnlyThere() {
        var closed = false
        let model = MoveWorkspaceModel(facts: facts { $0.left = ["vendor/kitty"] }, mover: Recorder()) {
            closed = true
        }
        let card = CardSpy()
        model.card = card
        #expect(model.isShown)
        #expect(model.sheet.warnings.last?.contains("`vendor/kitty` stays on This Mac") == true)
        model.press(.confirm)
        model.movedButKept("Permission denied")
        #expect(model.sheet.problem?.reason == "fix-reattach moved to dev-1, but This Mac kept its copy.")
        #expect(model.sheet.problem?.output == "Permission denied")
        #expect(model.sheet.steps.first { $0.title == "Clean up This Mac" }?.progress == .interrupted("kept"))
        model.press(.close)
        #expect(closed && card.closes == 1)
        #expect(!model.isShown)
    }

    @Test func anAutomationsMoveClonesItsProjectFirst() {
        var facts = AutomationMoveFacts(automation: "Nightly audit", from: "This Mac", to: "dev-1")
        facts.runs = 14
        let recorder = Recorder()
        let model = MoveAutomationModel(facts: facts, mover: recorder) {}
        #expect(model.sheet.primary?.title == "Move to dev-1")
        #expect(model.sheet.lines.map(\.title) == ["Nightly audit"])
        facts.cloneProject = "drakkar"
        let clone = MoveAutomationModel(facts: facts, mover: recorder) {}
        #expect(clone.sheet.primary?.title == "Add drakkar and move")
        clone.press(.confirm)
        #expect(clone.steps == [.clone, .send, .importing, .deleteOnSource])
        #expect(clone.sheet.footnote == "Nothing changes on This Mac until dev-1 confirms")
        clone.failed("dev-1 disconnected during Import.")
        #expect(clone.sheet.problem?.boxed == true)
        #expect(clone.sheet.primary?.title == "Try again")
        #expect(recorder.asked == ["move"])
    }

    @Test func anAutomationsMoveToAServerWithoutConnectionsWaitsForTurnOnSync() {
        var facts = AutomationMoveFacts(automation: "Nightly audit", from: "This Mac", to: "dev-1")
        facts.blocker = .connectionsOff
        let recorder = Recorder()
        let model = MoveAutomationModel(facts: facts, mover: recorder) {}
        #expect(model.sheet.blocker?.text == "dev-1 doesn't get connections: sync is off.")
        #expect(model.sheet.blocker?.link == "Turn on sync")
        #expect(model.sheet.blocker?.note == "All connections go to dev-1.")
        #expect(model.sheet.primary?.isEnabled == false)
        model.press(.confirm)
        #expect(recorder.asked.isEmpty)
        model.press(.blockerLink)
        #expect(recorder.asked == ["resolve"])
        // Turned on, the move goes on by itself.
        model.unblocked()
        #expect(model.sheet.blocker == nil)
        #expect(model.stage == .moving)
        #expect(recorder.asked == ["resolve", "move"])
    }

    @Test func aServerWithoutSystemdRunsAnAutomationOnlyWhileItsHostIsUp() {
        let thisMac = MachineSummary(name: "This Mac", address: "MacBook", kind: .thisMac)
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        var detail = MachineDetail()
        detail.noSystemd = true
        let moves = AutomationMoves()
        let machines = AutomationMachines(
            machines: MachinesModel(thisMac: thisMac, servers: [dev1], details: ["dev-1": detail]),
            delegate: moves
        )
        machines.places = ["morning": "dev-1"]
        #expect(
            machines.runsNote(of: "morning")
                == "Runs only while drakkar-host is up: no systemd on dev-1. The result comes to this Inbox when "
                + "Drakkar connects."
        )
        var facts = AutomationMoveFacts(automation: "Morning logs", from: "This Mac", to: "dev-1")
        let usual = MoveAutomationModel(facts: facts, mover: Recorder()) {}.sheet.intro
        #expect(usual?.hasSuffix("On a server it runs while this Mac is off.") == true)
        facts.targetWithoutSystemd = true
        let intro = MoveAutomationModel(facts: facts, mover: Recorder()) {}.sheet.intro
        #expect(intro?.hasSuffix("confirms. Runs only while drakkar-host is up: no systemd on dev-1.") == true)
    }

    @Test func addToNamesItsActionAndChecksAFolderFirst() {
        let recorder = Recorder()
        let model = AddToMachineModel(
            project: "drakkar",
            machine: "dev-4",
            origin: "github.com:DenoBY/drakkar",
            path: "~/projects/drakkar",
            adder: recorder
        ) {}
        #expect(model.actionTitle == "Clone")
        #expect(model.canConfirm)
        model.pick(.folder)
        #expect(model.actionTitle == "Use this folder")
        #expect(!model.canConfirm)
        model.folderChecked("drakkar: shares the first commit")
        #expect(model.canConfirm)
        model.failed(.notThisRepository(folder: "~/src/other", origin: "github.com:acme/other"))
        #expect(model.problemText?.reason == "~/src/other isn't drakkar")
        #expect(!model.canConfirm)
        model.pick(.clone)
        model.confirm()
        #expect(model.stage == .cloning(0, "Connecting to origin…"))
        model.failed(.noOriginAccess("Permission denied (publickey)."))
        model.sendInstead()
        #expect(model.way == .send)
        #expect(recorder.asked == ["check ~/projects/drakkar", "add clone ~/projects/drakkar"])
    }

    @Test func addToDoneClosesOnReturnAndAsksNothingMore() {
        let recorder = Recorder()
        var closed = 0
        let model = AddToMachineModel(
            project: "drakkar",
            machine: "dev-4",
            origin: "github.com:DenoBY/drakkar",
            path: "~/projects/drakkar",
            adder: recorder
        ) {
            closed += 1
        }
        model.added(path: "~/projects/drakkar", head: "main at a41c9e2")
        #expect(model.hints == [KeyHint("↵", "done")])
        model.confirm()
        model.cancel()
        #expect(closed == 2)
        #expect(recorder.asked.isEmpty)
    }

    @Test func useAFolderSaysWhyAFolderIsNotTheProjectAndWaitsForItsServer() {
        let model = AddToMachineModel(
            project: "Primrose",
            machine: "HardBox",
            origin: "github.com:acme/primrose",
            path: "~/projects/Primrose",
            adder: Recorder()
        ) {}
        model.pick(.folder)
        // Not a failure while the server is being connected: a muted line, and the button off.
        model.checkWaits()
        #expect(model.waitText == "Connecting to HardBox…")
        #expect(model.problemText == nil)
        #expect(!model.canConfirm)
        model.failed(.unreachable("No connection since 14:02."))
        #expect(model.waitText == nil)
        #expect(model.problemText?.reason == "Can't reach HardBox")
        #expect(model.problemText?.detail == "No connection since 14:02.")
        model.failed(.missingFolder("~/projects/Primrose"))
        #expect(model.problemText?.reason == "~/projects/Primrose doesn't exist on HardBox")
        #expect(model.problemText?.detail == "Pick Clone from origin or Send from this Mac to make it.")
        model.failed(.notARepository("~/projects/Primrose"))
        #expect(model.problemText?.reason == "~/projects/Primrose isn't a git repository")
        #expect(model.problemText?.detail == "Use a folder takes a clone of Primrose that is already there.")
        model.failed(.notThisRepository(folder: "~/projects/Primrose", origin: nil))
        #expect(model.problemText?.reason == "~/projects/Primrose isn't Primrose")
        #expect(model.problemText?.detail == "No commit in common, and it has no origin.")
        model.failed(.invalidPath("projects/Primrose"))
        #expect(model.problemText?.reason == "projects/Primrose isn't a path on HardBox")
        #expect(!model.canConfirm)
        // The folder checked once the server answers.
        model.folderChecked("Primrose: shares the first commit")
        model.pathChanged()
        model.folderChecked("Primrose: shares the first commit")
        #expect(model.canConfirm)
    }

    @Test func aFolderOfSeveralRepositoriesIsAddedAsAFolderOnly() {
        let model = AddToMachineModel(
            project: "shop",
            machine: "dev-4",
            origin: nil,
            path: "~/shop",
            severalRepositories: true,
            adder: Recorder()
        ) {}
        #expect(model.way == .folder)
        #expect(model.reasonOff(.clone) != nil)
        model.pick(.clone)
        #expect(model.way == .folder)
        let noGit = AddToMachineModel(
            project: "notes",
            machine: "dev-4",
            origin: nil,
            path: "~/notes",
            folderWithoutGit: "~/Documents/notes",
            adder: Recorder()
        ) {}
        #expect(noGit.subtitle == "~/Documents/notes · no git")
        #expect(!noGit.canConfirm)
    }

    @Test func removeFromWaitsForTheWorkspacesAndTellsWhatGoes() {
        var facts = PlaceRemovalFacts(project: "drakkar", machine: "dev-1", path: "~/projects/drakkar")
        facts.workspaces = 2
        var removed = 0
        let blocked = RemoveFromMachineModel(facts: facts) { _ in removed += 1 }
        #expect(blocked.reasonOff == "dev-1 still has 2 workspaces of drakkar: merge or delete them first.")
        blocked.confirm()
        #expect(removed == 0)
        facts.workspaces = 0
        facts.uncommitted = 1
        facts.branchesOnlyHere = ["wip"]
        let model = RemoveFromMachineModel(facts: facts) { _ in removed += 1 }
        #expect(
            model.losses == [
                "1 uncommitted change in its main checkout", "Branches only on dev-1, not in origin: `wip`",
            ]
        )
        let card = CardSpy()
        model.card = card
        model.confirm()
        model.confirm()
        // One Remove at a time; the card closes once the machine says the place went.
        #expect(removed == 1)
        #expect(card.closes == 0)
        model.removed()
        #expect(card.closes == 1)
    }

    @Test func removeFromWaitsForTheTabsAndLooksAgainAtAChangedFolder() {
        var facts = PlaceRemovalFacts(project: "sundial", machine: "dev-1", path: "~/srv/sundial")
        var removed = 0
        let model = RemoveFromMachineModel(facts: facts, tabsOpen: true) { _ in removed += 1 }
        #expect(model.reasonOff == "Close the tabs of sundial on dev-1 first.")
        model.confirm()
        #expect(removed == 0)

        let open = RemoveFromMachineModel(facts: facts) { _ in removed += 1 }
        open.confirm()
        facts.uncommitted = 1
        open.changed(to: facts)
        #expect(open.problem == "sundial on dev-1 changed: look again")
        #expect(open.reasonOff == nil)
        #expect(open.losses == ["1 uncommitted change in its main checkout"])
        open.confirm()
        #expect(removed == 2)
        open.refusedForTabs()
        #expect(open.problem == "Close the tabs of sundial on dev-1 first.")
    }

    @Test func theFolderPickerWalksTheServersFolders() {
        let recorder = Recorder()
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        let home = MachineSummary(name: "home", address: "me@home", health: .offline(since: "14:02"))
        let model = RemoteFolderModel(servers: [home, dev1], path: "~/projects/", browser: recorder)
        #expect(model.machine == "dev-1")
        model.load()
        #expect(!model.canOpen)
        model.listed(
            .folders([RemoteFolder("drakkar", isGit: true, note: "drakkar's place"), RemoteFolder("archive")])
        )
        #expect(model.folders.map(\.name) == ["..", "drakkar", "archive"])
        #expect(model.folders[1].detail == "git · drakkar's place")
        model.move(by: 1)
        model.move(by: 1)
        #expect(model.selected == "drakkar")
        #expect(model.target == "~/projects/drakkar")
        model.enter("archive")
        #expect(model.path == "~/projects/archive/")
        model.listed(.folders([]))
        #expect(model.isEmpty)
        #expect(model.folderName == "archive")
        model.enter("..")
        #expect(model.path == "~/projects/")
        model.pick(machine: "home")
        #expect(!model.canOpen)
        // An offline server is asked too: its browser says it can't be reached, and lists once it answers.
        #expect(
            recorder.asked == [
                "list ~/projects/ on dev-1", "list ~/projects/archive/ on dev-1", "list ~/projects/ on dev-1",
                "list ~/projects/ on home",
            ]
        )
    }

    @Test func thePickerWaitsForItsServerAndTriesAgainWhenItCantBeReached() {
        let recorder = Recorder()
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1", health: .connecting)
        let model = RemoteFolderModel(
            servers: [dev1],
            machine: "dev-1",
            path: "~/projects/",
            browser: recorder,
            choosesPlace: true
        ) { _ in }
        model.load()
        model.listed(.connecting)
        #expect(!model.canOpen)
        model.listed(.unreachable("The server took none of the keys or passwords offered."))
        #expect(!model.canOpen)
        // Try again connects again and waits; an attempt that fails too brings the box back, with Try again.
        model.tryAgain()
        #expect(model.listing == .connecting)
        model.listed(.unreachable("No connection since 14:02."))
        #expect(!model.canOpen)
        model.tryAgain()
        // The folder comes once the server answers.
        model.listed(.folders([RemoteFolder("drakkar", isGit: true)]))
        // The summary the picker opened with still says connecting: the listing says the server answered.
        #expect(model.canOpen)
        #expect(recorder.asked == ["list ~/projects/ on dev-1", "reconnect dev-1", "reconnect dev-1"])
    }

    @Test func anEmptyFolderKeepsItsWayUpAndSaysWhatItCanBe() {
        let recorder = Recorder()
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        let choose = RemoteFolderModel(
            servers: [dev1],
            machine: "dev-1",
            path: "~/projects/archive/",
            browser: recorder,
            choosesPlace: true
        ) { _ in }
        choose.load()
        choose.listed(.folders([]))
        #expect(choose.isEmpty)
        #expect(choose.emptyNote == "Choose it, or go up.")
        // `..` stays over the empty folder: the arrows light it and → goes up.
        #expect(choose.folders.map(\.name) == [".."])
        choose.move(by: 1)
        #expect(choose.selected == "..")
        choose.enter("..")
        #expect(choose.path == "~/projects/")
        let open = RemoteFolderModel(servers: [dev1], machine: "dev-1", path: "/", browser: recorder)
        open.load()
        open.listed(.folders([]))
        #expect(open.emptyNote == "Open it as a project, or go up.")
        // Nothing is above /.
        #expect(open.folders.isEmpty)
        let key = RemoteFolderModel(servers: [dev1], machine: "dev-1", browser: recorder, picksFile: true) { _ in }
        #expect(key.emptyNote == nil)
    }

    @Test func openOfAFolderWaitsForTheServerAndAMatchOpensByItsBox() {
        let recorder = Recorder()
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        let card = CardSpy()
        let model = RemoteFolderModel(servers: [dev1], machine: "dev-1", path: "~/projects/", browser: recorder)
        model.card = card
        model.load()
        model.listed(.folders([RemoteFolder("meridian", isGit: true), RemoteFolder("other", isGit: true)]))
        model.selected = "meridian"
        model.open()
        // The card stays while the server is asked: Open is off meanwhile.
        #expect(card.closes == 0)
        #expect(!model.canOpen)
        // The folder shares its origin with a project: its box opens it, Open stays off.
        model.matched(OriginMatch(project: "meridian", origin: "github.com:acme/meridian"))
        #expect(model.match?.title == "meridian is a project on this Mac")
        #expect(!model.canOpen)
        model.openSeparately()
        #expect(model.match == nil)
        // Another project's folder: why, under the list.
        model.refused("~/projects/meridian is already the folder of meridian")
        #expect(model.refusal == "~/projects/meridian is already the folder of meridian")
        #expect(model.canOpen)
        // Lighting another folder takes the words away.
        model.selected = "other"
        #expect(model.refusal == nil)
        model.open()
        model.opened()
        #expect(card.closes == 1)
        #expect(
            recorder.asked == [
                "list ~/projects/ on dev-1", "open ~/projects/meridian on dev-1",
                "open ~/projects/meridian on dev-1 separately", "open ~/projects/other on dev-1",
            ]
        )
        #expect(
            OriginMatch(project: "backend", origin: "github.com:acme/backend", machine: "dev-2").title
                == "backend is a project on dev-2"
        )
    }

    @Test func chooseOfAddToPicksAFolderOfItsServerForTheField() {
        let recorder = Recorder()
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        var chosen: [String] = []
        let card = CardSpy()
        let model = RemoteFolderModel(
            servers: [dev1],
            machine: "dev-1",
            path: "~/projects/",
            browser: recorder,
            choosesPlace: true
        ) { chosen.append($0) }
        model.card = card
        #expect(model.actionTitle == "Choose")
        model.load()
        model.listed(.folders([RemoteFolder("drakkar", isGit: true), RemoteFolder("archive")]))
        model.selected = "drakkar"
        model.open()
        #expect(chosen == ["~/projects/drakkar"])
        #expect(card.closes == 1)
        // It chooses, it does not open: the servers are not asked to.
        #expect(recorder.asked == ["list ~/projects/ on dev-1"])
        let open = RemoteFolderModel(servers: [dev1], browser: recorder)
        #expect(open.actionTitle == "Open")
        // Choose… of Add to names its one server in the title and offers no other; Open folder keeps its list.
        #expect(model.title == "Choose a folder on dev-1")
        #expect(!model.offersMachines)
        #expect(open.title == "Open folder on a server")
        #expect(open.offersMachines)
    }

    @Test func aMissingFolderListsTheNearestFolderAboveThatExists() {
        let recorder = Recorder()
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        var chosen: [String] = []
        let model = RemoteFolderModel(
            servers: [dev1],
            machine: "dev-1",
            path: "~/projects/drakkar/",
            browser: recorder,
            choosesPlace: true
        ) { chosen.append($0) }
        model.load()
        model.notFound()
        // Still walking up: no line until a folder is listed.
        #expect(model.path == "~/projects/")
        #expect(model.missingNote == nil)
        model.notFound()
        #expect(model.path == "~/")
        model.listed(.folders([RemoteFolder("apps")]))
        #expect(model.missingNote == "~/projects/drakkar doesn't exist on dev-1 yet — Add to creates it.")
        // Choose stays on, and takes the folder listed.
        #expect(model.canOpen)
        model.open()
        #expect(chosen == ["~/"])
        // Going anywhere takes the line away.
        model.enter("apps")
        #expect(model.missingNote == nil)
        model.listed(.folders([]))
        #expect(model.missingNote == nil)
        #expect(
            recorder.asked == [
                "list ~/projects/drakkar/ on dev-1", "list ~/projects/ on dev-1", "list ~/ on dev-1",
                "list ~/apps/ on dev-1",
            ]
        )

        // Open folder on a server, where nothing creates it; a path typed by hand walks up too.
        let open = RemoteFolderModel(servers: [dev1], machine: "dev-1", browser: recorder)
        open.path = "/srv/www"
        open.load()
        open.notFound()
        open.listed(.folders([]))
        #expect(open.path == "/srv/")
        #expect(open.missingNote == "/srv/www doesn't exist on dev-1.")
        // A path typed anew goes back to the folder asked for.
        open.path = "/srv/"
        open.load()
        open.listed(.folders([]))
        #expect(open.missingNote == nil)
    }

    @Test func aFolderThatCannotBeReadGoesUpToTheFolderAbove() {
        let recorder = Recorder()
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        let model = RemoteFolderModel(servers: [dev1], machine: "dev-1", path: "~/deploy/", browser: recorder)
        model.load()
        model.listed(.denied("Permission denied. Drakkar works as the ssh user; pick a folder it owns."))
        #expect(!model.canOpen)
        #expect(model.shownPath == "~/deploy")
        model.goUp()
        #expect(model.path == "~/")
        // `..` of the home goes to the folder above it on the server, and nothing is above /.
        model.listed(.folders([]))
        model.enter("..")
        #expect(model.path == "/home/")
        model.enter("..")
        #expect(model.path == "/")
        #expect(model.parentPath == nil)
        model.goUp()
        #expect(model.path == "/")
        #expect(
            recorder.asked == [
                "list ~/deploy/ on dev-1", "list ~/ on dev-1", "list /home/ on dev-1", "list / on dev-1",
            ]
        )
    }

    @Test(arguments: [
        ("~/projects/", "~/"), ("~/projects", "~/"), ("~/", "/home/"), ("~", "/home/"), ("/srv/www/", "/srv/"),
        ("/root/", "/"),
    ])
    func theFolderAboveAPathOfAServerWhoseHomeIsHomeDeploy(path: String, parent: String) {
        #expect(RemoteFolderModel.parent(of: path, home: "/home/deploy") == parent)
    }

    @Test func theFolderAboveTheHomeIsItsParentAndNothingIsAboveTheRootOrAHomeNotKnown() {
        #expect(RemoteFolderModel.parent(of: "~", home: "/home/deploy/") == "/home/")
        #expect(RemoteFolderModel.parent(of: "~/", home: "/root") == "/")
        #expect(RemoteFolderModel.parent(of: "/", home: "/home/deploy") == nil)
        #expect(RemoteFolderModel.parent(of: "~/", home: nil) == nil)
        #expect(RemoteFolderModel.parent(of: "projects", home: nil) == nil)
    }

    @Test func chooseOfKeyOnAMachinePicksAFileAndGoesIntoFolders() {
        let recorder = Recorder()
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        var chosen: [String] = []
        let model = RemoteFolderModel(
            servers: [dev1],
            machine: "dev-1",
            path: "~/.ssh/",
            browser: recorder,
            picksFile: true
        ) { chosen.append($0) }
        #expect(model.title == "Choose a file on dev-1")
        model.load()
        model.listed(.folders([RemoteFolder("old"), RemoteFolder("id_ed25519", isFile: true)]))
        // A folder is no key: only a file lit can be chosen.
        model.selected = "old"
        #expect(!model.canOpen)
        model.selected = "id_ed25519"
        #expect(model.canOpen)
        // A file is not gone into.
        model.enter("id_ed25519")
        #expect(model.path == "~/.ssh/")
        // A double click goes into a folder, and chooses a file.
        model.pick(RemoteFolder("old"))
        #expect(model.path == "~/.ssh/old/")
        model.listed(.folders([RemoteFolder("prod_ed25519", isFile: true)]))
        model.pick(RemoteFolder("prod_ed25519", isFile: true))
        #expect(chosen == ["~/.ssh/old/prod_ed25519"])
        #expect(recorder.asked == ["list ~/.ssh/ on dev-1", "list ~/.ssh/old/ on dev-1"])
    }

    @Test func scratchAsksBeforeAnotherMachineWhileItTalks() {
        let thisMac = MachineSummary(name: "This Mac", address: "MacBook", kind: .thisMac)
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        let home = MachineSummary(name: "home", address: "me@home", health: .offline(since: "14:02"))
        let requests = ScratchRequests()
        var talks = false
        let model = ScratchMachineModel(machines: MachinesModel(thisMac: thisMac, servers: [dev1, home])) { talks }
        model.delegate = requests
        #expect(model.showsButton)
        model.pick("home")
        #expect(model.current == "This Mac")
        talks = true
        model.pick("dev-1")
        #expect(model.asking == "dev-1")
        #expect(requests.asked.isEmpty)
        model.confirm()
        #expect(model.current == "dev-1")
        model.failedToStart("Claude sign-in expired on dev-1.")
        model.signIn()
        model.useThisMac()
        #expect(model.startProblem == nil)
        #expect(requests.asked == [.start(on: "dev-1"), .signIn("dev-1"), .start(on: "This Mac")])
        #expect(ScratchMachineModel.note(of: home) == "offline since 14:02")
        #expect(ScratchMachineModel.note(of: dev1) == nil)
        // The agent there while the server reconnects, is offline or updates; none while it answers.
        #expect(ScratchMachineModel.link(whileRunningOn: .connecting) == .reconnecting)
        #expect(ScratchMachineModel.link(whileRunningOn: .offline(since: "14:02")) == .detached(since: "14:02"))
        #expect(ScratchMachineModel.link(whileRunningOn: .updating) == .updating)
        #expect(ScratchMachineModel.link(whileRunningOn: .online) == nil)
        #expect(ScratchMachineModel.link(whileRunningOn: .failed(.signInExpired)) == nil)
    }

    @Test func whereToRunMovesAnAutomationThroughItsSheet() {
        let thisMac = MachineSummary(name: "This Mac", address: "MacBook", kind: .thisMac)
        let dev1 = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        let home = MachineSummary(name: "home", address: "me@home", health: .offline(since: "14:02"))
        let moves = AutomationMoves()
        let machines = AutomationMachines(
            machines: MachinesModel(thisMac: thisMac, servers: [dev1, home]),
            delegate: moves
        )
        machines.places = ["chats": "home"]
        #expect(machines.showsWhere)
        #expect(machines.label(of: "morning") == nil)
        #expect(machines.label(of: "chats") == home)
        #expect(machines.isReadOnly("chats"))
        #expect(machines.runsNote(of: "morning").hasPrefix("Runs on this Mac"))
        machines.pick("This Mac", for: "morning", named: "Morning logs")
        #expect(machines.sheet == nil)
        machines.pick("dev-1", for: "morning", named: "Morning logs")
        #expect(machines.sheet?.facts.to == "dev-1")
        machines.sheet?.press(.cancel)
        #expect(machines.sheet == nil)
        // A run under way is known before the move: the box under the field says it, and no sheet opens.
        moves.runs = true
        machines.pick("dev-1", for: "morning", named: "Morning logs")
        #expect(machines.sheet == nil)
        #expect(machines.problem(of: "morning")?.reason == "Morning logs runs now.")
        #expect(machines.problem(of: "morning")?.whatToDo == "Move it when the run ends.")
        #expect(machines.problem(of: "chats") == nil)
        machines.leave("morning")
        #expect(machines.problem == nil)
        machines.noSandbox = ["dev-1"]
        machines.places["morning"] = "dev-1"
        #expect(
            machines.sandboxProblem(of: "morning", runsCommands: true)
                == "Commands can't run on dev-1 without a sandbox."
        )
        // An automation whose agent runs no commands runs without a sandbox: nothing stops it there.
        #expect(machines.sandboxProblem(of: "morning", runsCommands: false) == nil)
    }
}
