#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// The project window in the Sessions mode with made-up sessions: `DRAKKAR_HARNESS=sessions`.
///
/// The project is a fresh git folder `drakkar` in a temporary directory, with real services except
/// the session store. `DRAKKAR_HARNESS_STATE` picks a state: `list` (default), `rename`,
/// `live` (the waiting session selected), `query` (`ghostty`), `branches` (the Branch menu open),
/// `branch` (`main` picked in it), `sdkmenu` (the Sessions menu open), `onlysdk` and `withoutsdk` (picked in it), `empty`, `session` (the Session screen at prompt 2), `find`
/// (with `attach` found), `unfold`, `continue` (Continue pressed), `gitlog` (the Git log open
/// under the list), `stars` (three favourites), `favourites` (the
/// same with the Favourites toggle on), `nofavourites` (the toggle on, nothing starred), `notices`
/// (the Session screen at a last turn with a task list, a long output line, peer messages and a recap), `loading`
/// (the list not given: Loading sessions…; with `DRAKKAR_HARNESS_LOADING_FOR=<s>` it comes that many seconds after
/// the start, and ↓ moves the selection with the keyboard the list had before it came), `reading` (the Session screen
/// with its transcript never read: Reading the transcript…).
///
/// `DRAKKAR_SESSIONS_ROOT=<repository>` opens that repository with its real sessions from
/// `~/.claude/projects` instead; `session` there opens the newest one.
@MainActor
final class SessionsHarness {
    private let store: AppStore
    private let coordinator: WindowCoordinator
    private let hooks = WindowHooks()
    private let mode = SessionsMode()
    private let root: URL
    private let state: String
    private let isReal: Bool
    /// Tenths of a second to wait for the rows: none for a list that never comes.
    private let rowWaits: Int

    init(terminalApp: TerminalApp) {
        let environment = ProcessInfo.processInfo.environment
        let base = URL(filePath: NSTemporaryDirectory() + "drakkar-sessions", directoryHint: .isDirectory)
        let realRoot = environment["DRAKKAR_SESSIONS_ROOT"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        root = realRoot ?? base.appending(path: "drakkar", directoryHint: .isDirectory)
        state = environment["DRAKKAR_HARNESS_STATE"] ?? "list"
        isReal = realRoot != nil
        let support = AppSupportFolder(url: base.appending(path: "support", directoryHint: .isDirectory))
        let runner = SystemProcessRunner()
        let appState = FileAppStateStore(folder: support)
        // Even with the real sessions, the trash and the agents' home stay out of the user's folders; only the real
        // sessions are read from the user's Claude Code folder.
        let homes = SandboxHomes(root: base)
        let trash = FileFlowStore.trash(into: base.appending(path: "Trash", directoryHint: .isDirectory))
        let claude =
            realRoot == nil
            ? homes.claude
            : ClaudeFolders(environment: environment, home: NSHomeDirectory())
        let (thisMac, thisMacHooks) = HarnessMac.make(
            folder: support,
            trash: trash,
            storage: ThisMacHost.storage(in: support),
            claude: claude,
            home: homes.home
        )
        let git = HostGitClient(client: thisMac.client)
        let watcher = SystemFileWatcher(folders: FSEventsWatcher())
        let sample = TranscriptBoardSample.items + (state == "notices" ? TranscriptBoardSample.notices : [])
        let listing: BoardSessions.Listing =
            switch (state, environment["DRAKKAR_HARNESS_LOADING_FOR"].flatMap(Double.init)) {
            case ("loading", nil): .never
            case ("loading", let seconds?): .at(.now + .seconds(seconds))
            default: .atOnce
            }
        rowWaits =
            switch listing {
            case .atOnce: 50
            case .at: 300
            case .never: 0
            }
        let sessions: any SessionStore =
            realRoot == nil
            ? BoardSessions(
                root: root,
                sample: sample,
                sampleRoot: TranscriptBoardSample.root,
                listing: listing,
                readsTranscripts: state != "reading"
            )
            : HostSessionStore(client: thisMac.client)
        let services = StoreServices(
            git: MachineGit(git: git, workspaceSettings: HostWorkspaceSettings(client: thisMac.client)),
            worktrees: homes.worktrees(
                git: git,
                workspaceSettings: HostWorkspaceSettings(client: thisMac.client),
                maker: HostWorkspaceMaker(client: thisMac.client),
                scripts: HostWorkspaceMaker(client: thisMac.client),
                remover: HostWorkspaceMaker(client: thisMac.client)
            ),
            adapters: AgentAdapterSet([
                ClaudeAdapter(
                    locator: LoginShellAgentLocator.claude(runner: runner),
                    writeHookFiles: { endpoint, _ in
                        ClaudeLaunchFiles(
                            settings: try ClaudeParts.writeAgentFiles(for: endpoint, in: support, shim: nil).settings
                        )
                    }
                )
            ]),
            hookServer: LocalHookServer(receiver: thisMacHooks),
            sessions: sessions,
            settings: FileSettingsStore(folder: support),
            appState: appState,
            notifier: QuietNotifier(),
            fileWatcher: watcher,
            folderWatcher: HostFolderWatcher(client: thisMac.client),
            files: ThisMacHost.fileProbe(of: thisMac.client),
            agentFiles: HostAgentFiles(client: thisMac.client),
            inventory: HostWorktrees(client: thisMac.client),
            occupancy: HostWorktrees(client: thisMac.client),
            preferences: HostProjectPreferences(client: thisMac.client),
            commandLines: DarwinProcessTable(),
            leftBehind: HostWorktrees(client: thisMac.client),
            createFolder: { try FolderMaker().make(at: $0) }
        )
        store = AppStore(services: services, thisMac: thisMac, commandShortcut: Keymap.keys(ofNamed:in:))
        coordinator = WindowCoordinator(
            store: store,
            pool: TerminalPool(app: terminalApp, store: store, files: LocalMacFiles()),
            hooks: hooks
        )
        var parts = WindowParts.none
        parts.sessions = mode
        parts.windows = coordinator
        hooks.install(parts)
        try? FileManager.default.removeItem(at: support.url)
        let isDemo = realRoot == nil
        if isDemo, let preferences = Self.preferences(of: root, state: state) {
            try? PreferencesFile.write([preferences], in: support.url)
        }
        // The workspaces folder exists as in a real project: the temporary folder is under
        // `/private/var`, which path keys resolve to `/var` only for folders that exist.
        if isDemo {
            try? FileManager.default.createDirectory(
                at: root.appending(path: ".worktrees", directoryHint: .isDirectory),
                withIntermediateDirectories: true
            )
        }
        // The demo's git runs on this Mac's host: its client connects before the first call, which waits for it.
        store.machines.start()
        Task {
            if isDemo {
                try? await git.initRepository(at: root)
                // The checkout is on main, whatever init.defaultBranch says.
                _ = try? await runner.run(
                    ProcessRequest(
                        executable: "git",
                        arguments: ["symbolic-ref", "HEAD", "refs/heads/main"],
                        currentDirectory: root
                    )
                )
            }
            await self.build()
        }
    }

    private static func preferences(of root: URL, state: String) -> ProjectPreferences? {
        // Fix reattach, TerminalSurface protocol design, Port the session kitten.
        let starred = ["s1", "s12", "s17"]
        return switch state {
        case "stars": ProjectPreferences(root: root, favouriteSessions: starred)
        case "favourites": ProjectPreferences(root: root, favouriteSessions: starred, favouritesOnly: true)
        case "nofavourites": ProjectPreferences(root: root, favouritesOnly: true)
        case "onlysdk": ProjectPreferences(root: root, sdkSessions: .only)
        case "withoutsdk": ProjectPreferences(root: root, sdkSessions: .without)
        default: nil
        }
    }

    /// Opens the window; returns the harness to keep alive.
    func shown() -> SessionsHarness {
        coordinator.start()
        return self
    }

    private func build() async {
        await store.start(launchDirectory: nil)
        guard let project = await store.open(root) else { return }
        project.viewState.show(.sessions)
        try? await Task.sleep(for: .milliseconds(600))
        guard let window = NSApp.windows.first(where: { $0.isVisible }) else { return }
        window.setContentSize(NSSize(width: 1440, height: 860))
        window.center()
        // The sessions load after the window shows; the arrows only move once the selected row has its buttons.
        for _ in 0..<rowWaits {
            let controls = views(of: NSControl.self, in: window.contentView)
            if controls.contains(where: { $0.accessibilityLabel() == "View" }) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if state != "live", !isReal {
            // The list takes the arrows only while it has the keyboard, which a window in the background never gave it.
            // Loading: the list got the keyboard as the mode came on screen and keeps it while the rows come.
            let list = views(of: NSView.self, in: window.contentView).first { $0.accessibilityRole() == .list }
            if let list, state != "loading" { window.makeFirstResponder(list) }
            let rowsAboveDaemonSession = 4
            for _ in 0..<rowsAboveDaemonSession { send(key: "", modifiers: [], keyCode: Self.downArrow, in: window) }
        }
        // The row's buttons appear on the next turn of the run loop.
        try? await Task.sleep(for: .milliseconds(200))
        await applyState(in: window, project: project)
    }

    private func applyState(in window: NSWindow, project: ProjectStore) async {
        switch state {
        case "rename": press("Rename", in: window)
        case "continue": press("Continue", in: window)
        case "query": type("ghostty", in: window)
        case "branches", "agents", "sdkmenu":
            openFilterMenu(["branches": "Branch", "agents": "Agent"][state] ?? "Sessions", in: window)
        case "branch":
            openFilterMenu("Branch", in: window)
            type("main", inMenuOf: window)
        case "gitlog": project.viewState.toggleGitLog()
        case "empty":
            type("zzz", in: window)
            click(.checkBox, "Live only", in: window)
        case "session", "find", "unfold", "notices", "reading":
            await openSession(in: window)
        default: break
        }
    }

    private func openSession(in window: NSWindow) async {
        press("View", in: window)
        try? await Task.sleep(for: .milliseconds(500))
        // It opens at the last prompt; steps back to the second one, or the fourth unfolded.
        let steps = ["unfold": 2, "notices": 0, "reading": 0][state] ?? 4
        for _ in 0..<steps { press("Previous prompt", in: window) }
        if state == "find" {
            type("attach", in: window)
            send(key: "\r", modifiers: [], in: window)
        } else if state == "unfold" {
            press("Unfold all", in: window)
        }
    }

    // MARK: - Driving the window

    private func press(_ title: String, in window: NSWindow) {
        views(of: NSControl.self, in: window.contentView)
            .first { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityLabel() == title }?
            .accessibilityPerformPress()
    }

    private func click(_ role: NSAccessibility.Role, _ title: String, in window: NSWindow) {
        guard
            let toggle = views(of: NSView.self, in: window.contentView).first(where: {
                $0.accessibilityRole() == role && $0.accessibilityLabel() == title
            }),
            let event = mouseEvent(at: NSPoint(x: toggle.bounds.midX, y: toggle.bounds.midY), in: toggle)
        else { return }
        toggle.mouseDown(with: event)
    }

    private func openFilterMenu(_ name: String, in window: NSWindow) {
        _ = views(of: FilterChip.self, in: window.contentView)
            .first { $0.name == name && !$0.isHiddenOrHasHiddenAncestor }?
            .accessibilityPerformPress()
    }

    /// Types in the search of the open menu and picks the first match.
    private func type(_ text: String, inMenuOf window: NSWindow) {
        guard let editor = window.firstResponder as? NSTextView else { return }
        editor.insertText(text, replacementRange: editor.selectedRange())
        send(key: "\r", modifiers: [], in: window)
    }

    private static let downArrow: UInt16 = 125
    private static let returnKey: UInt16 = 36

    private func type(_ text: String, in window: NSWindow) {
        send(key: "f", modifiers: .command, in: window)
        guard let editor = window.firstResponder as? NSTextView else { return }
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func send(key: String, modifiers: NSEvent.ModifierFlags, keyCode: UInt16 = 0, in window: NSWindow) {
        let code: UInt16 = key == "\r" ? Self.returnKey : keyCode
        guard
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: key,
                charactersIgnoringModifiers: key,
                isARepeat: false,
                keyCode: code
            )
        else { return }
        if modifiers.contains(.command), window.contentView?.performKeyEquivalent(with: event) == true { return }
        window.sendEvent(event)
    }

    private func mouseEvent(at point: NSPoint, in view: NSView) -> NSEvent? {
        NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: view.convert(point, to: nil),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: view.window?.windowNumber ?? 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )
    }
}

/// The made-up sessions, in the harness project; every one reads as the same sample conversation.
private struct BoardSessions: SessionStore {
    let root: URL
    let listing: Listing
    /// False for a transcript that never comes.
    let readsTranscripts: Bool

    /// When the list is given.
    enum Listing {
        case atOnce
        case at(ContinuousClock.Instant)
        case never
    }
    /// The sample conversation, moved into `root`.
    let items: [TranscriptItem]

    init(root: URL, sample: [TranscriptItem], sampleRoot: URL, listing: Listing, readsTranscripts: Bool) {
        self.root = root
        self.listing = listing
        self.readsTranscripts = readsTranscripts
        items = Self.relocated(sample, from: sampleRoot, to: root)
    }

    private struct Board {
        var id: String
        var daysAgo: Int
        var time: (Int, Int)
        var title: String
        var branch: String
        var workspace = false
        var messages: Int
        var live: AgentPresence.Status?
        var sdk = false
        var agent = AgentKind.claude
    }

    private static let board: [Board] = [
        Board(
            id: "s1",
            daysAgo: 0,
            time: (17, 58),
            title: "Fix reattach after ssh drop",
            branch: "fix-reattach",
            workspace: true,
            messages: 34,
            live: .waiting
        ),
        Board(
            id: "s2",
            daysAgo: 0,
            time: (17, 57),
            title: "Ring buffer for pane scrollback",
            branch: "ring-buffer",
            workspace: true,
            messages: 27,
            live: .busy
        ),
        Board(
            id: "s3",
            daysAgo: 0,
            time: (16, 58),
            title: "Update the README for the daemon protocol",
            branch: "docs-update",
            workspace: true,
            messages: 12,
            live: .idle
        ),
        Board(
            id: "s4",
            daysAgo: 0,
            time: (15, 21),
            title: "Write a commit message for the staged changes",
            branch: "main",
            messages: 2,
            sdk: true
        ),
        Board(id: "s5", daysAgo: 0, time: (15, 20), title: "Daemon: one pty per session", branch: "main", messages: 48),
        Board(
            id: "s6",
            daysAgo: 0,
            time: (11, 42),
            title: "why does the git panel flicker when I press ⌘9 twice",
            branch: "main",
            messages: 7
        ),
        Board(
            id: "s7",
            daysAgo: 1,
            time: (19, 5),
            title: "Pin the Ghostty commit in CI",
            branch: "ghostty-pin",
            messages: 23
        ),
        Board(id: "s8", daysAgo: 1, time: (16, 30), title: "Audit of daemon/conn.py", branch: "main", messages: 9),
        Board(
            id: "s9",
            daysAgo: 1,
            time: (14, 12),
            title: "Summarize the diff of fix-reattach for review",
            branch: "fix-reattach",
            workspace: true,
            messages: 2,
            sdk: true
        ),
        Board(
            id: "s10",
            daysAgo: 1,
            time: (12, 10),
            title: "Logo: drakkar hull from a curly brace",
            branch: "main",
            messages: 41
        ),
        Board(
            id: "s11",
            daysAgo: 1,
            time: (10, 15),
            title: "Review tab: send notes to the agent at once",
            branch: "review-notes",
            workspace: true,
            messages: 56
        ),
        Board(
            id: "s12",
            daysAgo: 2,
            time: (21, 40),
            title: "TerminalSurface protocol design",
            branch: "main",
            messages: 61
        ),
        Board(
            id: "s13",
            daysAgo: 3,
            time: (17, 2),
            title: "ghostty metal layer goes blank after resize on the external display",
            branch: "ghostty-resize",
            workspace: true,
            messages: 18
        ),
        Board(
            id: "s14",
            daysAgo: 4,
            time: (13, 31),
            title: "Generate a title for this session",
            branch: "main",
            messages: 2,
            sdk: true
        ),
        Board(
            id: "s15",
            daysAgo: 4,
            time: (13, 30),
            title: "Sidebar: one section at a time",
            branch: "main",
            messages: 22,
            agent: .codex
        ),
        Board(
            id: "s16",
            daysAgo: 5,
            time: (10, 5),
            title: "Commit dialog over the project window",
            branch: "main",
            messages: 15
        ),
        Board(
            id: "s17",
            daysAgo: 11,
            time: (9, 0),
            title: "Port the session kitten to Swift",
            branch: "main",
            messages: 74,
            agent: .codex
        ),
        Board(
            id: "s18",
            daysAgo: 14,
            time: (9, 0),
            title: "Benchmark libghostty against SwiftTerm",
            branch: "main",
            messages: 11
        ),
        Board(
            id: "s19",
            daysAgo: 17,
            time: (9, 0),
            title: "Project skeleton: SwiftPM + AppKit",
            branch: "main",
            messages: 38
        ),
    ]

    private func date(daysAgo: Int, time: (Int, Int)) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        return calendar.date(bySettingHour: time.0, minute: time.1, second: 0, of: day) ?? day
    }

    private var summaries: [SessionSummary] {
        Self.board.map { session in
            let cwd =
                session.workspace
                ? root.appending(path: ".worktrees/\(session.branch)", directoryHint: .isDirectory) : root
            let updated = date(daysAgo: session.daysAgo, time: session.time)
            return SessionSummary(
                id: session.id == "s5" ? "7f3a2c1e-4b6d-4e0a-9c3f-2a1b0c9d8e7f" : session.id,
                agent: session.agent,
                cwd: cwd,
                title: session.title,
                titleSource: .generated,
                branch: session.branch,
                messageCount: session.messages,
                startedAt: updated.addingTimeInterval(-78 * 60),
                updatedAt: updated,
                isHeadless: session.sdk,
                transcript: URL(filePath: "/dev/null")
            )
        }
    }

    func sessions(in scope: SessionScope) async -> [SessionSummary] { summaries }

    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        let list = summaries
        return switch listing {
        case .atOnce: AsyncStream { $0.yield(list) }
        case .never: AsyncStream { _ in }
        case .at(let instant):
            AsyncStream { continuation in
                let wait = Task {
                    guard (try? await Task.sleep(until: instant)) != nil else { return }
                    continuation.yield(list)
                }
                continuation.onTermination = { _ in wait.cancel() }
            }
        }
    }

    func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem] { items }

    func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        let items = items
        guard readsTranscripts else { return AsyncThrowingStream { _ in } }
        return AsyncThrowingStream { $0.yield(items) }
    }

    func liveSessions() async -> [AgentPresence] { live }

    func liveSessionUpdates() -> AsyncStream<[AgentPresence]> {
        let current = live
        return AsyncStream { $0.yield(current) }
    }

    private var live: [AgentPresence] {
        Self.board.compactMap { session in
            session.live.map { AgentPresence(pid: 1, sessionID: session.id, status: $0) }
        }
    }

    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {}
    func hasTranscript(ofSession sessionID: String) async -> Bool? { false }

    /// The sample's paths moved into the harness project, so they show relative to it.
    private static func relocated(_ items: [TranscriptItem], from old: URL, to new: URL) -> [TranscriptItem] {
        let oldPath = old.path(percentEncoded: false)
        let newPath =
            new.path(percentEncoded: false).hasSuffix("/")
            ? String(new.path(percentEncoded: false).dropLast()) : new.path(percentEncoded: false)
        func move(_ text: String) -> String { text.replacingOccurrences(of: oldPath, with: newPath) }
        func move(_ call: ToolCall) -> ToolCall {
            var call = call
            call.argument = move(call.argument)
            return call
        }
        return items.map { item in
            switch item {
            case .toolCall(let call):
                return .toolCall(move(call))
            case .edit(var edit):
                edit.path = move(edit.path)
                return .edit(edit)
            default:
                return item
            }
        }
    }
}

private struct QuietNotifier: Notifier {
    var activations: AsyncStream<BannerNotification.Activation> { AsyncStream { _ in } }
    func requestAuthorization() async -> Bool { false }
    func permission() async -> NotificationPermission { .notDetermined }
    func post(_ notification: BannerNotification) async {}
    func clear(tabID: String) async {}
    func refreshPending() async {}
    func pendingCounts() async -> AsyncStream<Int> { AsyncStream { _ in } }
}
#endif
