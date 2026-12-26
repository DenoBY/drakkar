#if DEBUG
import AppKit
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The project window with servers: labels, links, sheets, Sessions, Inbox, Backlog, the bell and Scratch.
///
/// `DRAKKAR_HARNESS=window` with:
///
/// - remote-labels (ring-buffer on dev-1, the branch button on it), remote-reconnecting, remote-notes-waiting (the
///   same with three Review notes waiting in its pane), remote-offline,
///   remote-offline-menu, remote-lost, remote-signin, remote-updating (ring-buffer's link to dev-1), remote-moving
///   (fix-reattach on its way, its row);
/// - remote-move-<check, working, noplace, nospace, many, notpushed, progress, lost, failed, clauderr, done,
///   setupfailed, kept>: Move
///   fix-reattach to dev-1 (dev-3 for noplace), and remote-moveto: its row menu with Move to ›;
/// - remote-addto-<choose, cloning, sending, folder, errorigin, errspace, errlink, errclone, errlong, nogit, done>,
///   remote-addto-<connecting, unreachable, missing, notrepo> (Use a folder's check while dev-4 is being connected,
///   after connecting failed, of a folder not there, of a folder without git),
///   remote-remove, remote-remove-<blocked, tabs, changed>; remote-branch-menu (YOUR BRANCH's menu with Add to and
///   Remove from), remote-removed (its notice with Undo);
/// - remote-startfail-<claude, other>: ring-buffer's agent the server did not start; remote-flow (a server agent's
///   change of a flow);
/// - remote-folder-<browse, loading, empty, empty-choose (the same in Choose… of Add to), error (with Go up),
///   offline, connecting (dev-1 being connected), unreachable (connecting to dev-1 failed, with Try again), match,
///   choose (Choose… of Add to), missing (~/projects/ not on dev-1, ~ listed), missing-choose (the same in Choose… of
///   Add to)>, remote-picker (the "+" menu);
/// - remote-inbox, remote-inbox-filter (dev-1's items while they load), remote-inbox-offline; remote-backlog;
/// - remote-bell (the history with the machines' problems and what happened without this Mac);
/// - remote-notice-<moved, restarted, signin> (a machine's news in the stack);
/// - remote-sessions, -sessions-filter, -sessions-loading, -sessions-loading-all (Sessions of all machines);
/// - remote-scratch, -scratch-menu, -scratch-nosign, -scratch-reconnecting, -scratch-lost: a Scratch tab on dev-1;
/// - remote-wssettings, -wssettings-menu, -wssettings-dev: Workspace settings with the Machine select on This Mac,
///   with its list open, on dev-1.
///
/// Sample machines: this Mac, dev-1, home-server offline since 14:02, dev-2 with its sign-in expired, dev-3.
@MainActor
final class RemoteScreensHarness {
    let state: String
    let marks: MachineMarks
    let sheets: MachineSheets
    let bell: MachineBell
    private let quiet = QuietMachines()
    /// The models the window shows, held while it does.
    private var held: [AnyObject] = []

    init(state: String) {
        self.state = state
        let machines = MachinesHarnessFixture.machines(
            for: "remote",
            projects: FileManager.default.homeDirectoryForCurrentUser
        )
        machines.servers = Self.servers(for: state)
        marks = MachineMarks(machines: machines)
        bell = MachineBell(machines: machines, onRowBegan: { _ in nil }, onRowGone: { _ in })
        sheets = MachineSheets(
            moveTargets: { project, workspace in
                MoveTarget.targets(
                    of: project.project.name,
                    from: "This Mac",
                    machines: machines.servers.filter { $0.name != "dev-2" },
                    places: ["dev-1": "~/projects/\(project.project.name)"]
                )
                .filter { _ in !workspace.isMain }
            },
            move: { _, _, _ in nil },
            runningMove: { _ in nil },
            openFolder: { [quiet] machine in
                RemoteFolderModel(servers: machines.servers, machine: machine, browser: quiet)
            }
        )
    }

    /// The host of dev-1 and of home-server in the samples.
    static let dev1Host = HostID(rawValue: "dev-1-host")
    static let homeHost = HostID(rawValue: "home-server-host")

    /// Projects that live only on servers: backend on dev-1, website on home-server, offline.
    static let serverProjects = [
        Project(
            root: URL(filePath: "/home/deploy/srv/backend/", directoryHint: .isDirectory),
            lastOpened: Date(),
            rootHost: dev1Host
        ),
        Project(
            root: URL(filePath: "/home/deno/website/", directoryHint: .isDirectory),
            lastOpened: Date(timeIntervalSinceNow: -7_200),
            rootHost: homeHost
        ),
    ]

    /// dev-1 as the state wants it, then the other sample servers.
    private static func servers(for state: String) -> [MachineSummary] {
        var dev1 = MachinesHarnessFixture.dev1
        switch state {
        case "remote-bell": dev1.health = .attention(.noGitAccess)
        case "remote-offline", "remote-offline-menu", "remote-inbox-offline": dev1.health = .offline(since: "14:20")
        case "remote-signin": dev1.health = .failed(.signInExpired([.claude]))
        case "remote-updating": dev1.health = .updating
        case "remote-reconnecting", "remote-notes-waiting": dev1.health = .connecting
        default: break
        }
        var dev3 = MachinesHarnessFixture.dev3
        dev3.health = .attention(.signInExpiring(.claude, days: 3, method: .token))
        return [dev1, MachinesHarnessFixture.home, MachinesHarnessFixture.dev2, dev3]
    }

    /// Gives the window its machines.
    func add(to parts: inout WindowParts) {
        parts.machines = marks
        parts.machineSheets = sheets
        parts.machineBell = bell
        guard state.hasPrefix("remote-sessions") else { return }
        let sessions = SessionsMode()
        sessions.machines = marks
        parts.sessions = sessions
        held.append(sessions)
    }

    /// Sessions of all machines: two of the sample sessions on dev-1, two on home-server, offline;
    /// remote-sessions-filter lists home-server's, remote-sessions-loading dev-1's while they load (none listed yet),
    /// remote-sessions-loading-all every machine's while dev-1's load.
    func showSessions(of project: ProjectStore) {
        let isLoadingAlone = state == "remote-sessions-loading"
        for index in [1, 2] where !isLoadingAlone { marks.places[.session("\(index)")] = "dev-1" }
        for index in [4, 5] { marks.places[.session("\(index)")] = "home-server" }
        // The project's place is dev-1's in these states.
        let place = MarkedThing.branch(project.project.root.path)
        switch state {
        case "remote-sessions-filter": marks.filters[.sessions] = "home-server"
        case "remote-sessions-loading":
            marks.filters[.sessions] = "dev-1"
            marks.loadingSessions = [place]
        case "remote-sessions-loading-all": marks.loadingSessions = [place]
        default: break
        }
        project.viewState.show(.sessions)
    }

    /// Puts drakkar's window in the state: what lives where, then the sheet or menu the state shows.
    func apply(
        to project: ProjectStore,
        window: NSWindow,
        sidebar: WorkspacesSidebar?,
        scratch: ScratchWindowController?,
        store: AppStore
    ) async {
        let workspace = { (name: String) in project.workspaces.first { $0.folderName == name } }
        guard let ring = workspace("ring-buffer"), let fix = workspace("fix-reattach") else { return }
        marks.places[.workspace(ring.path.path)] = "dev-1"
        marks.places[.branch(project.project.root.path)] = "dev-1"
        if let tab = project.tabState.tab(for: ring) { project.tabState.activate(tab) }
        holdNotes(for: ring, in: project)
        showLink(of: ring.path.path)
        if state == "remote-moving" { marks.moves[fix.path.path] = MoveMark(target: "dev-1", share: 0.62) }
        if state == "remote-offline-menu" { sidebar?.showMenu(forWorkspace: "ring-buffer") }
        if state == "remote-moveto" { sidebar?.showMenu(forWorkspace: "fix-reattach") }
        if state == "remote-branch-menu" { sidebar?.showMainMenu() }
        presentSheet(of: fix, project: project.project.name, over: window)
        if state == "remote-bell" { fillBell() }
        if state == "remote-picker" { placeServerProjects(store) }
        if state.hasPrefix("remote-inbox") { markInbox(store) }
        failStart(of: ring, in: project)
        notify(store)
        if state.hasPrefix("remote-scratch") { showScratch(scratch, store: store) }
    }

    /// The sheet the state shows over the window: Move, Add to, Remove from, Open folder on a server.
    private func presentSheet(of fix: WorkspaceModel, project: String, over window: NSWindow) {
        if state.hasPrefix("remote-move-") { MachineSheets.present(move(fix, project: project), over: window) }
        if state.hasPrefix("remote-addto") { MachineSheets.present(addTo(project), over: window) }
        if state.hasPrefix("remote-remove") { MachineSheets.present(remove(project), over: window) }
        if state.hasPrefix("remote-folder") { MachineSheets.present(folder(), over: window) }
    }

    private func showLink(of path: String) {
        let link: PaneLink? =
            switch state {
            case "remote-reconnecting", "remote-notes-waiting": .reconnecting
            case "remote-offline", "remote-offline-menu": .detached(since: "14:20")
            case "remote-lost": .lost(at: "03:12")
            case "remote-signin": .signInExpired([.claude])
            case "remote-updating": .updating
            default: nil
            }
        marks.links["dev-1"] = link
    }

    /// Three Review notes Send gave ring-buffer's agent while dev-1 reconnects, for remote-notes-waiting.
    private func holdNotes(for ring: WorkspaceModel, in project: ProjectStore) {
        guard state == "remote-notes-waiting", let pane = project.tabState.tab(for: ring)?.agentPane else { return }
        let notes = ["uptime() in seconds, say so in the key", "a test for a restart", "keep the old field"]
            .enumerated()
            .map { index, text in
                LineNote(
                    note: ReviewNote(
                        path: "app/health.py",
                        line: 12 + index,
                        code: "",
                        text: text,
                        isOnRemovedLine: false
                    ),
                    onRemovedLine: false
                )
            }
        let waiting = WaitingReviewNotes(copy: PathKey.normalized(ring.path), pane: pane.id, notes: notes)
        project.places.cachedHeldNotes = HeldReviewNotes(base: [:], notes: [:], waiting: [waiting])
    }

    /// ring-buffer's agent the server did not start, for the remote-startfail states.
    private func failStart(of ring: WorkspaceModel, in project: ProjectStore) {
        guard state.hasPrefix("remote-startfail"), let pane = project.tabState.tab(for: ring)?.agentPane else { return }
        project.panePrograms.paneDidNotStart(
            pane,
            onServer: state == "remote-startfail-claude" ? .agentNotInstalled : .refused("No space left on device.")
        )
    }

    /// The notice the state shows.
    ///
    /// A server agent's change of a flow, a place taken off dev-1 with Undo, or a machine's news.
    /// The bell of remote-bell: what happened without this Mac, dev-2's expired sign-in, dev-3's setup-token two hours
    /// from its end and dev-1 refused by github.com five hours ago.
    private func fillBell() {
        bell.cameBack(AwaySummary(since: "23:40", events: 12, waiting: 2, machines: ["dev-1", "dev-3"]))
        var dev1 = MachineDetail()
        dev1.git = GitFacts(refused: ["github.com"])
        var dev3 = MachineDetail()
        dev3.agents[.claude] = MachineAgentFacts(signIn: SignInFacts(method: .token, until: "11 Nov"))
        marks.machines.details["dev-1"] = dev1
        marks.machines.details["dev-3"] = dev3
        bell.noteRows()
        bell.noteBegan("dev-3:expiring", at: Date(timeIntervalSinceNow: -7_200))
        bell.noteBegan("dev-1:git", at: Date(timeIntervalSinceNow: -18_000))
    }

    /// The projects that live only on servers as the "+" menu and Welcome label them; dev-1 tells its home.
    private func placeServerProjects(_ store: AppStore) {
        let backend = Self.serverProjects[0].root.standardizedFileURL
        let website = Self.serverProjects[1].root.standardizedFileURL
        let servers = marks.machines.servers
        guard let dev1 = servers.first(where: { $0.name == "dev-1" }),
            let home = servers.first(where: { $0.name == "home-server" })
        else { return }
        marks.machines.places[backend] = [MachinePlace(machine: dev1, path: "~/srv/backend")]
        marks.machines.places[website] = [MachinePlace(machine: home, path: "~/website")]
        marks.machines.serverOnly[backend] = ServerOnlyProject(name: "backend", machine: "dev-1")
        marks.machines.serverOnly[website] = ServerOnlyProject(name: "website", machine: "home-server")
        store.machines.noteReached(
            "dev-1",
            ServerReach(hostId: Self.dev1Host, home: URL(filePath: "/home/deploy/", directoryHint: .isDirectory))
        )
    }

    private func notify(_ store: AppStore) {
        if state.hasPrefix("remote-notice-") {
            notifyMachine(store)
            return
        }
        guard state == "remote-flow" || state == "remote-removed", let window = store.appWindows.windows.first?.id
        else { return }
        if state == "remote-removed" {
            let removed = RemovedPlace(
                id: UUID(),
                place: ProjectPlace(hostId: HostID(rawValue: "dev-1"), path: URL(filePath: "/home/deploy/srv/sundial")),
                root: URL(filePath: "/Users/me/Projects/sundial"),
                project: "sundial",
                machine: "dev-1"
            )
            store.noticeCenter.post(.placeRemoved(removed), category: nil, in: .project(window))
            return
        }
        let notice = AgentRequestNotice(
            id: UUID(),
            subject: .flowLine(FlowLineRef(flow: "checks", line: "claude/hooks/npm-test")),
            agent: .claude,
            title: "Claude wants to add a check · npm test",
            place: "Claude on dev-1",
            machine: "dev-1"
        )
        store.noticeCenter.post(.agentRequest(notice), category: nil, in: .project(window))
    }

    /// A machine's news of remote-notice-<moved, restarted, signin> in the stack.
    private func notifyMachine(_ store: AppStore) {
        let news: MachineNotice =
            switch state {
            case "remote-notice-moved":
                .moved(MovedWorkspace(workspace: "fix-reattach", machine: "dev-1", agentTabs: 2, setup: "uv sync"))
            case "remote-notice-restarted": .restarted(machine: "dev-1", sessions: 2, at: "03:12")
            default: .signInExpired(.claude, machine: "dev-1", workspaces: ["ring-buffer", "fix-reattach"])
            }
        // Show goes to a tab of drakkar, as the move's and the restart's go to the tab of their pane.
        let project = store.appWindows.projects.first
        let shows = news.isMoved || state == "remote-notice-restarted"
        store.appNotices.post(news, showing: shows ? project?.tabs.first : nil, of: project)
    }

    // MARK: - Move

    private func move(_ workspace: WorkspaceModel, project: String) -> MoveWorkspaceModel {
        let stage = state.replacing("remote-move-", with: "")
        var facts = MoveFacts(
            workspace: workspace.name,
            project: project,
            from: "This Mac",
            to: stage == "noplace" ? "dev-3" : "dev-1",
            branch: workspace.name
        )
        facts.commitsNotInOrigin = stage == "notpushed" ? 0 : 3
        facts.isPushed = stage != "notpushed"
        facts.uncommitted = stage == "many" ? 128 : 4
        facts.untracked = stage == "many" ? 41 : 2
        facts.agentTabs = 2
        facts.agent = .claude
        facts.inHistory = stage == "many" ? 4 : (stage == "noplace" ? 1 : 0)
        facts.copyFiles = [".env", "config/local.toml"]
        facts.left = stage == "many" ? ["vendor/kitty"] : []
        facts.setup = "uv sync"
        facts.size = "3.5 MB"
        facts.agentWorking = stage == "working"
        facts.needsPlace = stage == "noplace"
        facts.agentUpdate =
            ["progress", "lost", "clauderr"].contains(stage)
            ? VersionChange(agent: .claude, from: "2.1.94", to: "2.1.96") : nil
        if stage == "nospace" { facts.blocker = .noSpace(free: "80 MB", needed: "1.2 GB") }
        let model = MoveWorkspaceModel(facts: facts, mover: quiet) {}
        held.append(model)
        guard !["check", "working", "noplace", "nospace", "many", "notpushed"].contains(stage) else { return model }
        model.press(.confirm)
        switch stage {
        case "progress":
            model.finished(.updateAgent)
            model.started(.send, share: 0.6)
        case "lost":
            model.finished(.updateAgent)
            model.lost(at: 62)
        case "failed":
            model.finished(.send)
            model.finished(.importing)
            model.failed(.verify, reason: "src/daemon/conn.py changed during the move.")
        case "clauderr":
            model.failed(
                .updateAgent,
                reason: "dev-1 couldn't download Claude Code: no connection to storage.googleapis.com.",
                output: "claude install 2.1.96\nError: download failed: connect ETIMEDOUT storage.googleapis.com:443"
            )
        case "kept":
            model.movedButKept("rm: cannot remove '.drakkar/worktrees/fix-reattach/.venv': Permission denied")
        case "setupfailed":
            model.moved()
            model.setupFailed()
        case "setupwaits":
            model.moved()
            model.setupWaits()
        default:
            model.moved()
        }
        return model
    }

    // MARK: - Add to, Remove from

    private func addTo(_ project: String) -> AddToMachineModel {
        let stage = state.replacing("remote-addto-", with: "")
        let model = AddToMachineModel(
            project: stage == "nogit" ? "notes" : project,
            machine: "dev-4",
            origin: stage == "nogit" ? nil : "github.com:DenoBY/\(project)",
            path: "~/projects/\(project)",
            folderWithoutGit: stage == "nogit" ? "~/Documents/notes" : nil,
            adder: quiet
        ) {}
        held.append(model)
        switch stage {
        case "cloning":
            model.confirm()
            model.cloned(0.48, "Receiving objects: 48% (5,210/10,850) · 12.4 MB · 3.1 MB/s")
        case "sending":
            model.pick(.send)
            model.confirm()
            model.sent(packed: "212 MB", share: 0.61, line: "129 of 212 MB · 8.3 MB/s")
        case "folder":
            model.path = "~/src/\(project)"
            model.pick(.folder)
            model.folderChecked(
                "\(project): shares the first commit, origin github.com:DenoBY/\(project) · on main, clean"
            )
        case "errorigin":
            model.failed(
                .noOriginAccess(
                    "git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository."
                )
            )
        case "errspace": model.failed(.noSpace(free: "0.9 GB", needed: "2.4 GB", in: "/home"))
        case "errlink":
            model.path = "~/src/other"
            model.pick(.folder)
            model.failed(.notThisRepository(folder: "~/src/other", origin: "github.com:acme/other"))
        case "errclone":
            model.failed(
                .failed(
                    "fatal: destination path '/home/deploy/projects/\(project)' already exists and is not an empty "
                        + "directory."
                )
            )
        case "errlong":
            model.failed(
                .failed(
                    "error: RPC failed; curl 92 HTTP/2 stream 5 was not closed cleanly: CANCEL (err 8)\n"
                        + "error: 4211 bytes of body are still expected\n"
                        + "fetch-pack: unexpected disconnect while reading sideband packet\nfatal: early EOF"
                )
            )
        case "done": model.added(path: "~/projects/\(project)", head: "main at a41c9e2")
        default: checkFolder(model, stage: stage)
        }
        return model
    }

    /// Use a folder's check of the remote-addto-<connecting, unreachable, missing, notrepo> states.
    private func checkFolder(_ model: AddToMachineModel, stage: String) {
        let problems: [String: AddProblem] = [
            "unreachable": .unreachable("The server took none of the keys or passwords offered."),
            "missing": .missingFolder(model.path),
            "notrepo": .notARepository(model.path),
        ]
        guard stage == "connecting" || problems[stage] != nil else { return }
        model.pick(.folder)
        if let problem = problems[stage] { model.failed(problem) } else { model.checkWaits() }
    }

    private func remove(_ project: String) -> RemoveFromMachineModel {
        var facts = PlaceRemovalFacts(project: project, machine: "dev-1", path: "~/projects/\(project)")
        if state == "remote-remove-blocked" {
            facts.workspaces = 2
        } else if state != "remote-remove-tabs" {
            facts.uncommitted = 3
            facts.branchesOnlyHere = ["spike/ring-buffer", "wip"]
            facts.automations = ["Morning logs"]
        }
        let model = RemoveFromMachineModel(facts: facts, tabsOpen: state == "remote-remove-tabs") { _ in }
        if state == "remote-remove-changed" {
            var now = facts
            now.uncommitted = 1
            now.branchesOnlyHere = ["sun-angle"]
            now.automations = []
            model.changed(to: now)
        }
        held.append(model)
        return model
    }

    // MARK: - Open folder on a server

    private func folder() -> RemoteFolderModel {
        let stage = state.replacing("remote-folder-", with: "")
        let chooses = stage.hasSuffix("choose")
        let servers = marks.machines.servers.filter {
            $0.name == "dev-1" || $0.name == "home-server" && !chooses
        }
        let model = RemoteFolderModel(
            servers: servers,
            machine: stage == "offline" ? "home-server" : "dev-1",
            path: stage.hasPrefix("empty") ? "~/projects/archive/" : stage == "error" ? "~/deploy/" : "~/projects/",
            browser: quiet,
            choosesPlace: chooses,
            choose: chooses ? { _ in } : nil
        )
        held.append(model)
        switch stage {
        case "loading": break
        case "empty", "empty-choose": model.listed(.folders([]))
        case "connecting": model.listed(.connecting)
        case "offline": model.listed(.unreachable("No connection since 14:02."))
        case "unreachable":
            model.listed(.unreachable("The server took none of the keys or passwords offered."))
        case "error":
            model.listed(.denied("Permission denied. Drakkar works as the ssh user; pick a folder it owns."))
        case "missing", "missing-choose":
            // The browser found no ~/projects/: the picker lists ~ instead.
            model.load()
            model.notFound()
            model.listed(
                .folders([
                    RemoteFolder("apps"),
                    RemoteFolder("backups"),
                    RemoteFolder("deploy"),
                    RemoteFolder("primrose-old", isGit: true),
                    RemoteFolder("scripts"),
                ])
            )
        default:
            model.listed(
                .folders([
                    RemoteFolder("drakkar", isGit: true, note: "drakkar's place"),
                    RemoteFolder("backend", isGit: true, note: "open"),
                    RemoteFolder("meridian", isGit: true),
                    RemoteFolder("infra", isGit: true),
                    RemoteFolder("archive"),
                    RemoteFolder("scratch"),
                ])
            )
            model.selected = "meridian"
            if stage == "match" {
                model.matched(OriginMatch(project: "meridian", origin: "github.com:acme/meridian"))
            }
        }
        return model
    }

    // MARK: - Inbox, Scratch

    /// The first two items come from dev-1, the last from home-server; dev-1's still load in -filter.
    private func markInbox(_ store: AppStore) {
        let items = store.inbox.visibleItems
        for item in items.prefix(2) { marks.places[.inboxItem(item.id.uuidString)] = "dev-1" }
        if let last = items.last, items.count > 2 { marks.places[.inboxItem(last.id.uuidString)] = "home-server" }
        // The card shows a server's item: its machine after the project.
        if let first = items.first { store.inbox.select(first.id) }
        if state == "remote-inbox-filter" {
            marks.filters[.inbox] = "dev-1"
            marks.loading = [.inbox: ["dev-1"]]
        }
    }

    private func showScratch(_ scratch: ScratchWindowController?, store: AppStore) {
        let model = ScratchMachineModel(machines: marks.machines)
        scratch?.machine = model
        held.append(model)
        store.scratch.show()
        guard let tab = store.scratch.activeTab else { return }
        switch state {
        case "remote-scratch-nosign":
            let expired = ExpiredSignIns()
            held.append(expired)
            store.scratch.signIns = expired
            let waiting = store.scratch.newTab(.agent, on: HostID(rawValue: "dev-1"))
            model.tabs[waiting.id] = ScratchTabServer(name: "dev-1")
        case "remote-scratch-reconnecting":
            store.scratch.newTab(.shell, on: nil)
            store.scratch.activate(tab)
            model.tabs[tab.id] = ScratchTabServer(name: "dev-1", link: .reconnecting)
        case "remote-scratch-lost":
            model.tabs[tab.id] = ScratchTabServer(name: "dev-1", link: .lost(at: "03:12"))
            endAgent(of: tab, in: store)
        default:
            model.tabs[tab.id] = ScratchTabServer(name: "dev-1")
        }
    }

    private func endAgent(of tab: ScratchTab, in store: AppStore) {
        Task {
            for _ in 0..<50 {
                if let pane = tab.pane, pane.command != nil {
                    store.scratch.paneExited(pane, code: 0)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Fills the backlog's first two tasks' machines: they run in ring-buffer on dev-1.
    func markBacklog(of project: ProjectStore) {
        if let backlog = project.rootBacklog {
            for task in backlog.tasks.prefix(2) {
                marks.places[.backlogTask(task.number, root: backlog.root)] = "dev-1"
            }
        }
    }
}

@MainActor
private final class ExpiredSignIns: ScratchSignIns {
    func isSignInExpired(of agent: AgentKind, on host: HostID) -> Bool { true }
}

/// Machines that answer nothing: the harness sets every stage itself.
@MainActor
private final class QuietMachines: WorkspaceMoving, PlaceAdding, RemoteFolderBrowsing {
    func move(stopAgent: Bool, runSetup: Bool) {}
    func cancel() {}
    func retry() {}
    func resolve(_ blocker: MoveBlocker) {}
    func addOtherWays() {}
    func add(_ way: AddWay, at path: String) {}
    func chooseFolder() {}
    func check(folder: String) {}
    func setUpGitAccess() {}
    func initializeGit() {}
    func list(_ path: String, on machine: String) {}
    func open(_ path: String, on machine: String, separately: Bool) {}
    func addAsPlace(of match: OriginMatch, _ path: String, on machine: String) {}
    func reconnect(_ machine: String) {}
    func home(of machine: String) -> String? { "/home/deploy" }
}
#endif
