import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Sessions on disk for the store tests: summaries, transcripts, the registry, renames.
final class ListedSessions: SessionStore, Sendable {
    let summaries = Mutex<[SessionSummary]>([])
    let live = Mutex<[AgentPresence]>([])
    let items = Mutex<[TranscriptItem]>([])
    let renames = Mutex<[String]>([])
    let requestedFolders = Mutex<[[URL]]>([])
    /// Holds the list back from new streams until ``publish(_:)``, as a slow read of many transcripts would.
    let hold = Mutex(false)
    /// Runs inside the next rename, before it returns, as other work would while the file is written.
    let duringRename = Mutex<(@MainActor @Sendable () async -> Void)?>(nil)

    func sessions(in scope: SessionScope) async -> [SessionSummary] { summaries.withLock { $0 } }

    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        requestedFolders.withLock { $0.append(scope.directories) }
        let current = summaries.withLock { $0 }
        let isHeld = hold.withLock { $0 }
        return AsyncStream { continuation in
            if !isHeld { continuation.yield(current) }
            listeners.withLock { $0.append(continuation) }
        }
    }

    private let listeners = Mutex<[AsyncStream<[SessionSummary]>.Continuation]>([])

    /// Lists `list` from now on and sends it to the streams open now, as a change on disk would.
    func publish(_ list: [SessionSummary]) {
        summaries.withLock { $0 = list }
        for listener in listeners.withLock({ $0 }) { listener.yield(list) }
    }

    func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem] {
        items.withLock { $0 }
    }

    func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        let current = items.withLock { $0 }
        return AsyncThrowingStream { $0.yield(current) }
    }

    func liveSessions() async -> [AgentPresence] { live.withLock { $0 } }

    func liveSessionUpdates() -> AsyncStream<[AgentPresence]> {
        let current = live.withLock { $0 }
        return AsyncStream { $0.yield(current) }
    }

    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {
        let hook = duringRename.withLock { hook in
            defer { hook = nil }
            return hook
        }
        if let hook { await hook() }
        renames.withLock { $0.append("\(session.id)=\(title)") }
    }

    func hasTranscript(ofSession sessionID: String) async -> Bool? {
        summaries.withLock { $0.contains { $0.id == sessionID } }
    }
}

/// An app store on fakes whose sessions come from ``ListedSessions``.
@MainActor
struct SessionsHarness {
    let store: AppStore
    let sessions = ListedSessions()
    let files = FakeFiles()
    let root: URL
    let preferences: FakePreferences

    init(
        workspaces: [String] = [],
        branch: String = "main",
        root: URL = URL(filePath: "/projects/\(UUID().uuidString)/project", directoryHint: .isDirectory),
        preferences: FakePreferences = FakePreferences()
    ) {
        self.root = root
        self.preferences = preferences
        files.add(root, .folder)
        let git = FakeGit(root: root, repository: FakeRepository(branch: branch, workspaces: workspaces))
        let worktrees = FakeWorktrees(git: git)
        store = AppStore(
            services: StoreServices(
                git: MachineGit(git: git, workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent)),
                worktrees: worktrees,
                adapters: AgentAdapterSet([
                    ClaudeAdapter(
                        locator: FakeLocator(),
                        writeHookFiles: { _, _ in ClaudeLaunchFiles(settings: URL(filePath: "/hooks.json")) }
                    )
                ]),
                hookServer: FakeHookServer(),
                sessions: sessions,
                settings: FakeSettings(),
                appState: FakeAppState(),
                notifier: FakeNotifier(),
                fileWatcher: FakeWatcher(),
                folderWatcher: FakeWatcher(),
                files: files,
                agentFiles: AgentFilesSync.onThisMac,
                environment: [:],
                inventory: FakeInventory(worktrees: worktrees),
                occupancy: FakeOccupancy(),
                preferences: preferences,
                commandLines: DarwinProcessTable(),
                leftBehind: MachineProcesses.onThisMac(),
                createFolder: { try FolderMaker().make(at: $0) }
            ),
            thisMac: .inProcess(),
            commandShortcut: { _, _ in nil }
        )
    }

    func open() async -> ProjectStore {
        await store.start(launchDirectory: nil)
        return await store.opened(root)
    }

    func folder(_ relative: String) -> URL {
        relative.isEmpty ? root : root.appending(path: relative, directoryHint: .isDirectory)
    }
}

private let now = Date(timeIntervalSince1970: 1_791_900_000)

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    return calendar
}

private func summary(
    _ id: String,
    title: String = "Title",
    in cwd: URL = URL(filePath: "/p/"),
    branch: String? = "main",
    hoursAgo: Double = 1,
    isHeadless: Bool = false
) -> SessionSummary {
    SessionSummary(
        id: id,
        agent: .claude,
        cwd: cwd,
        title: title,
        titleSource: .generated,
        branch: branch,
        messageCount: 4,
        startedAt: nil,
        updatedAt: now.addingTimeInterval(-hoursAgo * 3600),
        isHeadless: isHeadless,
        transcript: URL(filePath: "/t/\(id).jsonl")
    )
}

private func row(
    _ summary: SessionSummary,
    place: SessionPlace = .main,
    live: Bool = false,
    favourite: Bool = false
) -> SessionRow {
    SessionRow(
        summary: summary,
        place: place,
        liveness: live ? .elsewhere(status: .working) : .ended,
        when: "",
        isFavourite: favourite
    )
}

@Suite("Sessions list")
struct SessionListingTests {
    @Test("Rows are grouped by day, newest first, sdk sessions among them")
    func grouping() {
        let rows = [
            row(summary("old", hoursAgo: 24 * 30)),
            row(summary("today", hoursAgo: 1)),
            row(summary("yesterday", hoursAgo: 25)),
            row(summary("week", hoursAgo: 24 * 4)),
            row(summary("tool", hoursAgo: 2, isHeadless: true)),
            row(summary("live", hoursAgo: 0.1), live: true),
        ]
        let listing = SessionListing(rows: rows, filter: SessionFilter(), now: now, calendar: utc)
        #expect(listing.groups.map(\.day) == [.today, .yesterday, .thisWeek, .earlier])
        #expect(listing.rows.map(\.id) == ["live", "today", "tool", "yesterday", "week", "old"])
        #expect((listing.searched, listing.live) == (6, 1))
    }

    @Test(
        "Sessions keeps all, those without sdk or only sdk ones; only Without sdk leaves them out of the counts",
        arguments: [
            (SDKSessionsFilter.all, ["live-tool", "a", "tool"], 3, 1, 2),
            (.without, ["a"], 1, 0, 1),
            (.only, ["live-tool", "tool"], 3, 1, 2),
        ]
    )
    func sdkFilter(sdk: SDKSessionsFilter, ids: [String], searched: Int, live: Int, favourites: Int) {
        let rows = [
            row(summary("a", branch: "main", hoursAgo: 1), favourite: true),
            row(summary("tool", branch: "docs", hoursAgo: 2, isHeadless: true), favourite: true),
            row(summary("live-tool", branch: "docs", hoursAgo: 0.1, isHeadless: true), live: true),
        ]
        let listing = SessionListing(rows: rows, filter: SessionFilter(sdk: sdk), now: now, calendar: utc)
        #expect(listing.rows.map(\.id) == ids)
        #expect((listing.searched, listing.live, listing.favourites) == (searched, live, favourites))
        #expect(listing.agents.map(\.sessions) == [searched])
        #expect(listing.branches.map(\.sessions).reduce(0, +) == searched)
        #expect((listing.sdk, listing.withoutSDK) == (2, 1))
    }

    @Test("Clear filters takes off Only sdk with the others and leaves Without sdk")
    func clearedFilter() {
        #expect(SessionFilter(sdk: .only).narrows)
        #expect(!SessionFilter(sdk: .without).narrows)
        #expect(SessionFilter(text: "x", liveOnly: true, sdk: .only).cleared == SessionFilter())
        #expect(SessionFilter(text: "x", favouritesOnly: true, sdk: .without).cleared == SessionFilter(sdk: .without))
    }

    @Test("Text matches the title or the branch; branch and Live only filters narrow the list")
    func filters() {
        let rows = [
            row(summary("a", title: "Pin the Ghostty commit", branch: "main")),
            row(summary("b", title: "Ring buffer", branch: "ghostty-resize"), place: .removedWorkspace(name: "ws-2")),
            row(
                summary("c", title: "Docs", branch: "worktree-ws-1"),
                place: .workspace(name: "ws-1", path: URL(filePath: "/w")),
                live: true
            ),
            row(summary("d", title: "Tool", branch: "main", hoursAgo: 2, isHeadless: true)),
        ]
        func ids(_ filter: SessionFilter) -> [String] {
            SessionListing(rows: rows, filter: filter, now: now, calendar: utc).rows.map(\.id)
        }
        #expect(ids(SessionFilter(text: " GHOSTTY ")) == ["a", "b"])
        #expect(ids(SessionFilter(text: "WORKTREE")) == ["c"])
        #expect(ids(SessionFilter(branch: .branch("main"))) == ["a", "d"])
        #expect(ids(SessionFilter(branch: .workspaces)) == ["b", "c"])
        #expect(ids(SessionFilter(liveOnly: true)) == ["c"])
        #expect(ids(SessionFilter(branch: .branch("main"), sdk: .without)) == ["a"])
        #expect(ids(SessionFilter(text: "ghostty", branch: .workspaces)) == ["b"])
        #expect(SessionFilter(text: "x").narrows)
        #expect(SessionFilter(branch: .branch("main")).narrows)
    }

    @Test("Agent keeps one agent's sessions and counts each one's, sdk ones unless hidden")
    func agentFilter() {
        var codex = summary("b", branch: "main")
        codex.agent = .codex
        var tool = summary("c", isHeadless: true)
        tool.agent = .codex
        let rows = [row(summary("a", branch: "main")), row(codex), row(tool)]
        func listing(_ filter: SessionFilter) -> SessionListing {
            SessionListing(rows: rows, filter: filter, now: now, calendar: utc)
        }
        let picked = listing(SessionFilter(agent: .codex, sdk: .without))
        #expect(picked.rows.map(\.id) == ["b"])
        #expect(picked.agents.map(\.agent) == [.claude, .codex] && picked.agents.map(\.sessions) == [1, 1])
        #expect(listing(SessionFilter()).agents.map(\.sessions) == [1, 2])
        #expect(SessionFilter(agent: .codex).narrows)
        #expect(SessionFilter(agent: .codex).showing(rows[0]).agent == nil)
        #expect(SessionFilter(agent: .codex).showing(rows[1]).agent == .codex)
    }

    @Test("Favourites narrow with the branch and text filters, keep the day order, never bring back hidden sdk ones")
    func favouritesFilter() {
        let rows = [
            row(summary("a", title: "Pin the Ghostty commit", branch: "main", hoursAgo: 1), favourite: true),
            row(summary("b", title: "Ring buffer", branch: "ring", hoursAgo: 30), favourite: true),
            row(summary("c", title: "Ghostty resize", branch: "main", hoursAgo: 2)),
            row(summary("d", title: "Tool", branch: "main", isHeadless: true), favourite: true),
        ]
        func listing(_ filter: SessionFilter) -> SessionListing {
            SessionListing(rows: rows, filter: filter, now: now, calendar: utc)
        }
        let favourites = listing(SessionFilter(favouritesOnly: true, sdk: .without))
        #expect(favourites.rows.map(\.id) == ["a", "b"])
        #expect(favourites.groups.map(\.day) == [.today, .yesterday])
        #expect(favourites.favourites == 2)
        #expect(listing(SessionFilter(sdk: .without)).favourites == 2)
        #expect(listing(SessionFilter()).favourites == 3)
        let starredOnMain = SessionFilter(branch: .branch("main"), favouritesOnly: true)
        #expect(listing(starredOnMain).rows.map(\.id) == ["a", "d"])
        #expect(listing(SessionFilter(text: "ghostty", favouritesOnly: true)).rows.map(\.id) == ["a"])
        #expect(listing(SessionFilter(text: "ring", branch: .branch("main"), favouritesOnly: true)).rows.isEmpty)
        #expect(SessionFilter(favouritesOnly: true).narrows)
    }

    @Test("A branch keeps the sessions that recorded it, not every session that ran in the checkout")
    func branchOnly() {
        let rows = [
            row(summary("tokens", branch: "feature/ai-tokens")),
            row(summary("makeover", branch: "feature/ai-makeover", hoursAgo: 2)),
            row(summary("main", branch: "main", hoursAgo: 3)),
            row(summary("unknown", branch: nil, hoursAgo: 4)),
        ]
        let filter = SessionFilter(branch: .branch("feature/ai-tokens"))
        let listing = SessionListing(rows: rows, filter: filter, now: now, calendar: utc)
        #expect(listing.rows.map(\.id) == ["tokens"])
        #expect(listing.searched == 4)
    }

    @Test("The branches of the menu are those of the sessions, newest first, counted; sdk ones unless hidden")
    func branchCounts() {
        let rows = [
            row(summary("a", branch: "main", hoursAgo: 5)),
            row(summary("b", branch: "ring-buffer", hoursAgo: 1)),
            row(summary("c", branch: "main", hoursAgo: 2)),
            row(summary("d", branch: nil, hoursAgo: 3)),
            row(summary("tool", branch: "docs", hoursAgo: 0.5, isHeadless: true)),
        ]
        func branches(_ filter: SessionFilter) -> [SessionBranchCount] {
            SessionListing(rows: rows, filter: filter, now: now, calendar: utc).branches
        }
        let narrowed = SessionFilter(text: "zzz", branch: .branch("main"), liveOnly: true, sdk: .without)
        #expect(
            branches(narrowed) == [
                SessionBranchCount(name: "ring-buffer", sessions: 1), SessionBranchCount(name: "main", sessions: 2),
            ]
        )
        #expect(branches(SessionFilter()).map(\.name) == ["docs", "ring-buffer", "main"])
    }

    @Test("A branch is marked as a workspace's when one of its sessions ran in a workspace")
    func branchInWorkspace() {
        let rows = [
            row(summary("a", branch: "main", hoursAgo: 3)),
            row(summary("b", branch: "fix", hoursAgo: 2), place: .removedWorkspace(name: "ws-2")),
            row(summary("c", branch: "fix", hoursAgo: 1)),
        ]
        let branches = SessionListing(rows: rows, filter: SessionFilter(), now: now, calendar: utc).branches
        #expect(
            branches == [
                SessionBranchCount(name: "fix", sessions: 2, inWorkspace: true),
                SessionBranchCount(name: "main", sessions: 1),
            ]
        )
    }

    @Test("Times read like the board: now while live, the time, the weekday, the date")
    func dates() {
        let calendar = utc
        #expect(SessionDates.when(now, isBusy: true, now: now, calendar: calendar) == "now")
        #expect(
            SessionDates.when(now.addingTimeInterval(-3600), isBusy: false, now: now, calendar: calendar) == "13:00"
        )
        let fourDays = now.addingTimeInterval(-4 * 86_400)
        #expect(SessionDates.when(fourDays, isBusy: false, now: now, calendar: calendar) == "Fri 14:00")
        let lastYear = now.addingTimeInterval(-400 * 86_400)
        #expect(SessionDates.when(lastYear, isBusy: false, now: now, calendar: calendar) == "8 Sep 2025")
        #expect(SessionDates.ago(now.addingTimeInterval(-7200), now: now, calendar: calendar) == "2h ago")
        #expect(SessionDates.ago(now.addingTimeInterval(-30), now: now, calendar: calendar) == "just now")
        #expect(
            SessionDates.span(from: now.addingTimeInterval(-4680), to: now, now: now, calendar: calendar)
                == "13 Oct, 12:42 – 14:00"
        )
    }

    @Test(
        "How long ago changes at the next minute, hour or day, and no more once it shows the date",
        arguments: [
            (30, 60), (90, 120), (3599.5, 3600), (7300, 10_800), (86_399, 86_400),
            (90_000, 172_800), (6.5 * 86_400, 7 * 86_400), (8 * 86_400, nil),
        ] as [(Double, Double?)]
    )
    func agoChanges(elapsed: Double, change: Double?) {
        let ended = now.addingTimeInterval(-elapsed)
        let next = SessionDates.agoChanges(ended, after: now)
        #expect(next.map { $0.timeIntervalSince(ended) } == change)
        if let next {
            let calendar = utc
            let before = SessionDates.ago(ended, now: next.addingTimeInterval(-0.5), calendar: calendar)
            #expect(SessionDates.ago(ended, now: next, calendar: calendar) != before)
        }
    }

    @Test("A removed workspace's session can be continued; a live session continues in its own tab")
    func continueProblems() {
        #expect(row(summary("a"), place: .removedWorkspace(name: "ws-3")).continueProblem == nil)
        #expect(row(summary("a"), live: true).continueProblem != nil)
        #expect(row(summary("a")).continueProblem == nil)
        #expect(row(summary("a", branch: nil), place: .removedWorkspace(name: "ws-3")).branch == "ws-3")
    }
}

@MainActor
@Suite("Sessions store")
struct SessionsStoreTests {
    @Test("Places come from the folder a session ran in")
    func places() async {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        #expect(project.place(of: summary("a", in: harness.folder(""))) == .main)
        let workspace = project.place(of: summary("b", in: harness.folder(".worktrees/ws-1/sub")))
        guard case .workspace(let name, _) = workspace else {
            Issue.record("expected a workspace, got \(workspace)")
            return
        }
        #expect(name == "ws-1")
        #expect(
            project.place(of: summary("c", in: harness.folder(".worktrees/ws-9"))) == .removedWorkspace(name: "ws-9")
        )
        #expect(project.place(of: summary("d", in: URL(filePath: "/elsewhere/"))) == .elsewhere)
        let inWorkspace = summary("b", in: harness.folder(".worktrees/ws-1/sub"))
        #expect(PathKey.standard(project.checkout(of: inWorkspace)).hasSuffix(".worktrees/ws-1"))
        #expect(project.checkout(of: summary("a", in: harness.folder("sub"))) == project.project.root)
    }

    @Test("A session of a workspace removed from under the workspace root ran in a removed workspace, not elsewhere")
    func removedUnderWorkspaceRoot() async {
        let harness = SessionsHarness()
        let project = await harness.open()
        let root = URL(filePath: "/drakkar/worktrees", directoryHint: .isDirectory)
        project.watch.worktreeLayout = WorktreeLayout(root: root, repoKey: "project-1a2b")
        let removed = summary("a", in: root.appending(path: "project-1a2b/ws-7/sub", directoryHint: .isDirectory))
        #expect(project.place(of: removed) == .removedWorkspace(name: "ws-7"))
        #expect(
            project.place(of: summary("b", in: harness.folder(".worktrees/ws-9"))) == .removedWorkspace(name: "ws-9")
        )
        let other = summary("c", in: root.appending(path: "other-3c4d/ws-1", directoryHint: .isDirectory))
        #expect(project.place(of: other) == .elsewhere)
    }

    @Test("A session in a pane is live in its tab; one in the registry is live elsewhere")
    func liveness() async throws {
        let harness = SessionsHarness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let id = try #require(pane.sessionID)
        guard case .inTab(let tabID, let paneID, _) = project.liveness(of: id, live: []) else {
            Issue.record("expected the session in its tab")
            return
        }
        #expect((tabID, paneID) == (tab.id, pane.id))
        let other = AgentPresence(pid: 1, sessionID: "x", status: .waiting)
        #expect(project.liveness(of: "x", live: [other]) == .elsewhere(status: .needsYou))
        #expect(project.liveness(of: "y", live: [other]) == .ended)
    }

    @Test("The store lists the sessions of the root and the workspaces and opens one to read")
    func listAndView() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        harness.sessions.summaries.withLock {
            $0 = [summary("a", in: harness.folder("")), summary("b", in: harness.folder(".worktrees/ws-1"))]
        }
        harness.sessions.items.withLock {
            $0 = [.prompt(text: "Hi", date: nil), .answer(markdown: "Hello")]
        }
        let project = await harness.open()
        let store = SessionsStore(project: project)
        store.resume()
        #expect(await eventually { store.summaries.count == 2 })
        let folders = harness.sessions.requestedFolders.withLock { $0.last } ?? []
        #expect(folders.map(\.lastPathComponent) == ["project", "ws-1"])
        let rows = store.listing().rows
        // Nothing picked yet: the first row is shown selected, so ↑ stays on it and ↓ leaves it.
        #expect(store.selectedRow(in: rows)?.id == rows.first?.id)
        store.moveSelection(by: -1, in: rows)
        #expect(store.selectedID == rows.first?.id)
        store.moveSelection(by: 1, in: rows)
        #expect(store.selectedID == rows.last?.id)
        store.moveSelection(by: 1, in: rows)
        #expect(store.selectedID == rows.last?.id)
        let selected = try #require(store.selectedRow(in: rows))
        store.view(selected.summary)
        let viewer = try #require(store.viewer)
        #expect(await eventually { viewer.isLoaded })
        #expect(viewer.outline.map(\.result) == ["answer"])
        // Back (← or Esc) returns to the same row.
        store.closeViewer()
        #expect(store.viewer == nil)
        #expect(store.selectedRow(in: rows)?.id == selected.id)
        store.pause()
    }

    @Test("A list slower than the loading delay shows loading until it comes")
    func loadingShownWhileSlow() async {
        let harness = SessionsHarness()
        harness.sessions.hold.withLock { $0 = true }
        let project = await harness.open()
        let store = SessionsStore(project: project, loadingDelay: .milliseconds(20))
        store.resume()
        #expect(!store.isLoadingShown)
        #expect(await eventually { store.isLoadingShown })
        #expect(store.listed == nil)
        harness.sessions.publish([summary("a", in: harness.folder(""))])
        #expect(await eventually { store.listed != nil })
        #expect(!store.isLoadingShown)
        store.pause()
    }

    @Test("A list that comes before the loading delay leaves loading off")
    func quickListShowsNoLoading() async {
        let harness = SessionsHarness()
        harness.sessions.summaries.withLock { $0 = [summary("a", in: harness.folder(""))] }
        let project = await harness.open()
        // Longer than any run takes to list one session, so the delay never runs out here: only the list acts.
        let store = SessionsStore(project: project, loadingDelay: .seconds(60))
        store.resume()
        #expect(await eventually { store.listed != nil })
        #expect(!store.isLoadingShown)
        store.pause()
    }

    @Test("The shown list follows the filter off the main actor; after quick keys it matches the last one")
    func listedFollowsFilter() async {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        harness.sessions.summaries.withLock {
            $0 =
                (0..<500).map { summary("\($0)", title: "Fix order \($0)", in: harness.folder("")) }
                + [summary("ws", title: "Docs", in: harness.folder(".worktrees/ws-1"))]
        }
        let project = await harness.open()
        let store = SessionsStore(project: project)
        store.resume()
        #expect(await eventually { store.listed?.rows.count == 501 })
        #expect(store.listed?.rows.allSatisfy { !$0.when.isEmpty } == true)
        for text in ["o", "or", "ord", "orde", "order 49"] {
            store.filter.text = text
        }
        #expect(store.listed?.rows.count == 501)
        #expect(await eventually { store.listed?.rows.count == 11 })
        store.filter.text = "docs"
        #expect(
            await eventually {
                store.listed?.rows.map(\.place) == [.workspace(name: "ws-1", path: harness.folder(".worktrees/ws-1"))]
            }
        )
        store.pause()
    }

    @Test("Picking the checkout's branch narrows 19 of 19 to its sessions, workspaces apart")
    func pickCurrentBranch() async {
        let harness = SessionsHarness(workspaces: ["ws-1"], branch: "feature/ai-tokens")
        let branches = ["feature/ai-tokens", "main", "feature/ai-makeover"]
        harness.sessions.summaries.withLock {
            $0 = (0..<17).map { index in
                summary("s\(index)", in: harness.folder(""), branch: branches[index % 3], hoursAgo: Double(index + 1))
            }
            $0 += [
                summary("ws-a", in: harness.folder(".worktrees/ws-1"), branch: "worktree-ws-1", hoursAgo: 30),
                summary("ws-b", in: harness.folder(".worktrees/ws-2"), branch: "feature/ai-tokens", hoursAgo: 31),
            ]
        }
        let project = await harness.open()
        let store = SessionsStore(project: project)
        store.resume()
        #expect(await eventually { store.summaries.count == 19 && project.mainName == "feature/ai-tokens" })
        let all = store.listing()
        #expect((all.rows.count, all.searched) == (19, 19))

        #expect(
            all.branches.map(\.name) == ["feature/ai-tokens", "main", "feature/ai-makeover", "worktree-ws-1"]
        )
        #expect(all.branches.first?.sessions == 7)
        #expect(all.inWorkspaces == 2)

        store.filter.branch = .branch(project.mainName)
        let mine = store.listing()
        #expect((mine.rows.count, mine.searched) == (7, 19))
        #expect(mine.rows.allSatisfy { $0.summary.branch == "feature/ai-tokens" })
        // The screen shows the listing worked out off the main actor.
        #expect(await eventually { (store.listed?.rows.count, store.listed?.searched) == (7, 19) })

        store.filter.branch = .workspaces
        #expect(store.listing().rows.map(\.id) == ["ws-a", "ws-b"])
        store.pause()
    }

    @Test("Rename appends the title through the session store and shows it at once")
    func rename() async {
        let harness = SessionsHarness()
        harness.sessions.summaries.withLock { $0 = [summary("a", in: harness.folder(""))] }
        let project = await harness.open()
        let store = SessionsStore(project: project)
        store.resume()
        #expect(await eventually { !store.summaries.isEmpty })
        store.beginRename("a")
        #expect(store.renamingID == "a")
        await store.rename("a", to: "  Daemon: one pty per session ")
        #expect(store.renamingID == nil)
        #expect(harness.sessions.renames.withLock { $0 } == ["a=Daemon: one pty per session"])
        #expect(store.summaries.first?.title == "Daemon: one pty per session")
        #expect(store.summaries.first?.titleSource == .custom)
        store.pause()
    }

    @Test("A rename that finishes after another session was opened leaves that session's screen alone")
    func renameWhileViewingAnother() async throws {
        let harness = SessionsHarness()
        harness.sessions.summaries.withLock {
            $0 = [summary("a", title: "A", in: harness.folder("")), summary("b", title: "B", in: harness.folder(""))]
        }
        let project = await harness.open()
        let store = SessionsStore(project: project)
        store.resume()
        #expect(await eventually { store.summaries.count == 2 })
        let other = try #require(store.summaries.first { $0.id == "b" })
        harness.sessions.duringRename.withLock { $0 = { store.view(other) } }
        await store.rename("a", to: "Renamed")
        #expect(store.viewer?.summary.id == "b")
        #expect(store.viewer?.summary.title == "B")
        #expect(store.summaries.first { $0.id == "a" }?.title == "Renamed")
        store.pause()
    }

    @Test("A session asked for takes Favourites off the list, and the user's choice stays saved for the next launch")
    func askedSessionKeepsFavouritesSaved() async {
        let harness = SessionsHarness()
        harness.sessions.summaries.withLock {
            $0 = [summary("a", in: harness.folder("")), summary("b", in: harness.folder(""))]
        }
        let project = await harness.open()
        let store = SessionsStore(project: project)
        store.resume()
        #expect(await eventually { store.listed?.rows.count == 2 })
        store.toggleFavourite("b")
        store.filter.favouritesOnly = true
        #expect(await eventually { store.listed?.rows.map(\.id) == ["b"] })

        project.viewState.showSession("a")
        #expect(await eventually { store.selectedID == "a" })
        #expect(!store.filter.favouritesOnly)
        #expect(harness.preferences.first?.favouritesOnly == true)

        store.filter.favouritesOnly = true
        store.filter.favouritesOnly = false
        #expect(harness.preferences.first?.favouritesOnly == false)
        store.pause()
    }

    @Test("An sdk session asked for shows though Without sdk hides it, and the user's choice stays saved")
    func askedSessionKeepsWithoutSDKSaved() async {
        let harness = SessionsHarness()
        harness.sessions.summaries.withLock {
            $0 = [summary("a", in: harness.folder("")), summary("tool", in: harness.folder(""), isHeadless: true)]
        }
        let project = await harness.open()
        let store = SessionsStore(project: project)
        store.resume()
        defer { store.pause() }
        store.filter.sdk = .without
        #expect(await eventually { store.listed?.rows.map(\.id) == ["a"] })

        project.viewState.showSession("tool")
        #expect(await eventually { store.selectedID == "tool" })
        #expect(store.filter.sdk == .all)
        #expect(harness.preferences.first?.sdkSessions == .without)
    }

    @Test("The Sessions choice comes back after a restart; Clear filters keeps Without sdk and forgets Only sdk")
    func restoreSDKFilter() async {
        let first = SessionsHarness()
        let firstStore = SessionsStore(project: await first.open())
        firstStore.filter.sdk = .without
        firstStore.clearFilters()
        let second = SessionsHarness(root: first.root, preferences: first.preferences)
        let store = SessionsStore(project: await second.open())
        #expect(store.filter == SessionFilter(sdk: .without))

        store.filter.sdk = .only
        #expect(second.preferences.first?.sdkSessions == .only)
        store.clearFilters()
        #expect(store.filter == SessionFilter())
        #expect(second.preferences.first == nil)
    }

    @Test("A star toggles on a session id, marks its row and is kept with the app state with the toggle")
    func toggleFavourite() async {
        let harness = SessionsHarness()
        harness.sessions.summaries.withLock {
            $0 = [summary("a", in: harness.folder("")), summary("b", in: harness.folder(""))]
        }
        let project = await harness.open()
        let store = SessionsStore(project: project)
        store.resume()
        #expect(await eventually { store.listed?.rows.count == 2 })
        store.toggleFavourite("b")
        #expect(store.favourites == ["b"])
        #expect(await eventually { store.listed?.rows.first { $0.id == "b" }?.isFavourite == true })
        #expect(store.summaries.map { store.row(of: $0).isFavourite } == store.summaries.map { $0.id == "b" })
        store.filter.favouritesOnly = true
        #expect(await eventually { store.listed?.rows.map(\.id) == ["b"] })
        var saved = harness.preferences.first
        #expect(saved?.favouriteSessions == ["b"])
        #expect(saved?.favouritesOnly == true)
        store.toggleFavourite("b")
        store.clearFilters()
        #expect(store.favourites.isEmpty)
        saved = harness.preferences.first
        #expect(saved == nil)
        store.pause()
    }

    @Test("Favourites and the toggle come back after a restart")
    func restoreFavourites() async {
        let first = SessionsHarness()
        first.sessions.summaries.withLock { $0 = [summary("a", in: first.folder(""))] }
        let firstStore = SessionsStore(project: await first.open())
        firstStore.toggleFavourite("a")
        firstStore.filter.favouritesOnly = true
        let second = SessionsHarness(root: first.root, preferences: first.preferences)
        let store = SessionsStore(project: await second.open())
        #expect(store.favourites == ["a"])
        #expect(store.filter.favouritesOnly)
    }

    @Test("A favourite that leaves the list is dropped; one never listed here stays; an empty list drops nothing")
    func pruneFavourites() async {
        let root = URL(filePath: "/projects/\(UUID().uuidString)/project", directoryHint: .isDirectory)
        let state = FakePreferences()
        state.entries.withLock { $0 = [ProjectPreferences(root: root, favouriteSessions: ["a", "gone"])] }
        let empty = SessionsHarness(root: root, preferences: state)
        let unread = SessionsStore(project: await empty.open())
        unread.resume()
        #expect(await eventually { unread.isLoaded })
        #expect(unread.favourites == ["a", "gone"])
        unread.pause()

        // Sessions of another scope, such as after the workspaces moved, are not in this list.
        let harness = SessionsHarness(root: root, preferences: state)
        let a = summary("a", in: harness.folder(""))
        let b = summary("b", in: harness.folder(""))
        harness.sessions.summaries.withLock { $0 = [a, b] }
        let store = SessionsStore(project: await harness.open())
        store.resume()
        #expect(await eventually { store.summaries.map(\.id) == ["a", "b"] })
        store.toggleFavourite("b")
        #expect(store.favourites == ["a", "b", "gone"])

        harness.sessions.publish([a])
        #expect(await eventually { store.summaries.map(\.id) == ["a"] })
        #expect(store.favourites == ["a", "gone"])
        #expect(harness.preferences.first?.favouriteSessions == ["a", "gone"])
        store.pause()
    }

    @Test("Continue opens a claude tab that resumes the session; Fork in a workspace joins its tab")
    func reopen() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        let before = project.tabs.count
        let id = UUID().uuidString.lowercased()
        await project.reopen(summary(id, in: harness.folder("")), as: .continuing)
        #expect(project.tabs.count == before + 1)
        let pane = try #require(project.activeTab?.agentPane)
        #expect(await eventually { pane.command != nil })
        #expect(pane.sessionID == id)
        #expect(pane.command?.command?.contains("--resume \(id)") == true)

        let workspace = try #require(project.workspaces.first)
        project.tabState.open(workspace)
        let workspaceTab = try #require(project.tabState.tab(for: workspace))
        // Claude Code looks the session up by the folder it started in, a subfolder here.
        let subfolder = harness.folder(".worktrees/ws-1/sub")
        harness.files.add(subfolder, .folder)
        let original = UUID().uuidString.lowercased()
        await project.reopen(summary(original, in: subfolder), as: .fork)
        #expect(workspaceTab.orderedPanes.count == 2)
        let forked = try #require(workspaceTab.orderedPanes.last)
        #expect(await eventually { forked.command != nil })
        #expect(forked.command?.command?.contains("--fork-session") == true)
        #expect(forked.sessionID != original)
        #expect(forked.directory == subfolder)
        // A folder that is gone falls back to the workspace itself.
        let homeless = summary(UUID().uuidString.lowercased(), in: harness.folder(".worktrees/ws-1/gone"))
        await project.reopen(homeless, as: .continuing)
        #expect(workspaceTab.orderedPanes.last?.directory == workspace.path)
    }

    @Test("Continue of a removed workspace's session resumes it in main, the transcript where it is; Fork does nothing")
    func continueRemoved() async throws {
        let harness = SessionsHarness()
        let project = await harness.open()
        let id = UUID().uuidString.lowercased()
        let removed = summary(id, in: harness.folder(".worktrees/ws-9"))
        let before = project.tabs.count
        await project.reopen(removed, as: .fork)
        #expect(project.tabs.count == before)

        await project.reopen(removed, as: .continuing)
        #expect(project.tabs.count == before + 1)
        let tab = try #require(project.activeTab)
        #expect(tab.workspacePath == project.main.path)
        let pane = try #require(tab.agentPane)
        #expect(pane.directory == project.main.path)
        #expect(await eventually { pane.command?.command?.contains("--resume \(id)") == true })
    }

    @Test(
        "A session whose file is named by no UUID opens no tab, and a notice says so",
        arguments: [SessionReopen.continuing, .fork],
        ["--dangerously-skip-permissions", "s1", ""]
    )
    func unusableID(reopen: SessionReopen, id: String) async throws {
        let harness = SessionsHarness()
        let project = await harness.open()
        let before = project.tabs.count
        await project.reopen(summary(id, in: harness.folder("")), as: reopen)
        #expect(project.tabs.count == before)
        #expect(project.notice == .failure(title: "Session not opened", detail: "This session can't be continued."))
    }
}
