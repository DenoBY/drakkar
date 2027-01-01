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

/// The project window on a real throwaway repository with workspaces, with the Changes panel and a diff.
///
/// Run with `DRAKKAR_HARNESS=review`, `DRAKKAR_DEMO_ROOT=<empty folder>` and `DRAKKAR_HARNESS_STATE`:
/// review, nonotes (fix-reattach without notes), notes, sendmany (main with a note and a second claude tab, the two
/// named tests and api-docs, Send's menu of agents open), final, main, mainnotes (main with a note and a
/// claude tab), mainnoclaude (main with a note, no claude in its tabs), ring, endmenu, merge, mergemany (40 commits,
/// folded), mergemanyall (the same after Show all), squash,
/// conflict, delete, rollback (Rollback Changes from the daemon folder of main), rollbackmenu (the menu of
/// daemon/helper.py in CHANGED FILES), pushed, merged, mergeddeleted, tree (main with changes in nested folders),
/// treekeys (tree after ↓ ↓ ← ↓ in CHANGED FILES), treefolder (then ↑, onto a folder), statuses (main
/// with an added, an untracked, a deleted and a renamed file); the UNVERSIONED group: unversioned
/// (main with untracked files in folders, the group closed), unversionedmenu (the group's menu open);
/// navigation by keyboard: linetree (keyboard in CHANGED FILES, a cursor left in the diff), cursor, range (old 46–47 and new 47–49
/// picked), linemenu, copied, rangenote (its editor open), rangenoted (saved), outdated (the notes of
/// daemon/conn.py and one on lines 47–49 after the agent rewrote two of them), drafts (a note draft left in
/// tests/test_daemon.py), draftback (that file shown again, its editor back with the keyboard); the panel itself:
/// picker (the target list open on fix-reattach), empty (main without changes), gitlog (fix-reattach
/// with the Git log open), find (⌘F in daemon/conn.py, `daemon` and ↵); Ask: ask (the Ask panel on a conversation about
/// daemon/conn.py, lines 52–53 selected and a follow-up typed), ask-reading (that follow-up sent, its answer running
/// and reading daemon/session.py), ask-new (a new conversation beside two others), ask-none (the panel without
/// conversations), ask-term (Workspaces, the fix-reattach tab in front and
/// the panel on a question about the project); the compare switch: compare (main against origin/main, its commit not
/// pushed), comparemenu (the base list of fix-reattach); rolling back a hunk: hunkhover (↶ on the
/// attach block of main's daemon/conn.py), hunkdone (that block rolled back a few seconds after the
/// window opens, the notice shown); worktrees: deletecopy (Delete fix-reattach with two
/// agent copies inside, one with work), deletebusy (the copy with work runs a process), deletedkept (ring-buffer
/// deleted, its unmerged branch kept: the notice), copyreview (the agent copy reviewed against its parent),
/// wsmenu (the context menu of a workspace without commits),
/// external (an external worktree reviewed against main), pushname (Push branch of the unnamed ws-5),
/// pushtaken (the same with its proposed name already on origin); the Merge… editor on a
/// sample file with five changes, two of them conflicts: merge-editor, merge-editor-all (after »« All, unchanged
/// lines unfolded), merge-editor-ask (after »« All, the question Apply asks), merge-editor-long (a conflict on a line
/// wider than a column), merge-editor-simple (after Resolve simple, scrolled to the second conflict, joined),
/// merge-editor-half (after »« All, the left side of the first conflict taken, the right one waiting),
/// merge-editor-taken (after »« All, both sides of the first conflict taken);
/// resolving a conflict yourself, on daemon/conn.py, daemon/helper.py (deleted on main) and a binary assets/Drakkar.icns:
/// resolve (Can't merge cleanly with Resolve myself), conflicts (Conflicts on the merge of main into fix-reattach),
/// conflicts-deleted
/// (daemon/helper.py selected: Keep, Delete), conflicts-binary (assets/Drakkar.icns selected), conflicts-replace
/// (assets/Drakkar.icns changed after the stop, Accept main pressed: the question it asks), conflicts-rebase (on
/// the rebase onto main), conflicts-done (every file resolved); Conflicts closed halfway: stopped (the yellow last
/// line of the panel), stopped-rebase (the same for a rebase), stopped-menu (its menu),
/// stopped-sidebar (the workspace's yellow row in the Workspaces sidebar). Git runs for real (a bare `origin` sits next to the project); claude is a
/// stand-in script.
@MainActor
final class ReviewHarness {
    private let store: AppStore
    private let coordinator: WindowCoordinator
    private let center: ReviewCenter
    private let review: ReviewCoordinator
    private let hooks: WindowHooks
    private let gitFeature: GitFeature
    private let state: String
    private let root: URL
    private let runner = SystemProcessRunner()
    /// This Mac's host, which keeps the Ask states' conversations.
    private let hostClient: HostClient
    private static let log = DrakkarLog(.app)

    init(terminalApp: TerminalApp) {
        let environment = ProcessInfo.processInfo.environment
        root = URL(filePath: environment["DRAKKAR_DEMO_ROOT"] ?? NSTemporaryDirectory() + "drakkar-review-demo")
        state = environment["DRAKKAR_HARNESS_STATE"] ?? "review"
        // What a conflict's choice removes goes to a Trash in the demo folder, never the user's.
        let trash = FileFlowStore.trash(into: root.appending(path: "Trash", directoryHint: .isDirectory))
        let homes = SandboxHomes(root: root)
        let thisMac = HarnessMac.make(
            folder: AppSupportFolder(url: root.appending(path: "host", directoryHint: .isDirectory)),
            trash: trash,
            storage: .inMemory,
            claude: homes.claude,
            home: homes.home,
            ask: AskHarnessSample.parts
        ).host
        let git = HostGitClient(client: thisMac.client)
        let claude = root.appending(path: "fake-claude.sh")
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
                    locator: HarnessLocator(claude: claude),
                    writeHookFiles: { _, _ in ClaudeLaunchFiles(settings: URL(filePath: "/dev/null")) }
                )
            ]),
            hookServer: HarnessHookServer(),
            sessions: HarnessSessions(),
            settings: HarnessSettings(state == "final" ? Self.finalSettings : Settings()),
            appState: HarnessAppState(),
            notifier: SilentNotifier(),
            fileWatcher: SystemFileWatcher(folders: FSEventsWatcher()),
            folderWatcher: HostFolderWatcher(client: thisMac.client),
            files: ThisMacHost.fileProbe(of: thisMac.client),
            agentFiles: HostAgentFiles(client: thisMac.client),
            inventory: HostWorktrees(client: thisMac.client),
            occupancy: HostWorktrees(client: thisMac.client),
            commandLines: DarwinProcessTable(),
            leftBehind: HostWorktrees(client: thisMac.client),
            createFolder: { try FolderMaker().make(at: $0) }
        )
        store = AppStore(services: services, thisMac: thisMac, commandShortcut: Keymap.keys(ofNamed:in:))
        hostClient = thisMac.client
        let pool = TerminalPool(app: terminalApp, store: store, files: LocalMacFiles())
        hooks = WindowHooks()
        gitFeature = GitFeature(
            services: GitScreenServices(details: git, files: HostProjectFiles(client: thisMac.client)),
            hooks: hooks
        )
        coordinator = WindowCoordinator(store: store, pool: pool, hooks: hooks)
        let files = HostProjectFiles(client: thisMac.client)
        let blocks = HostBlockRollbacker(client: thisMac.client)
        center = ReviewCenter(
            services: ReviewServices(
                trash: { try await files.serving($1).trash($0) },
                readFile: { try await files.serving($1).contents(of: $0) },
                fileSize: { try await files.serving($1).size(of: $0) },
                rollBackBlocks: { try await blocks.rollBack($0) },
                details: git
            ),
            app: store
        )
        review = ReviewCoordinator(center: center, pool: pool, hooks: hooks)
        var parts = WindowParts.none
        parts.review = review
        parts.git = gitFeature
        parts.tabContent = gitFeature.tabContent.merging(review.tabContent) { git, _ in git }
        parts.windows = coordinator
        hooks.install(parts)
    }

    private static var finalSettings: Settings {
        var settings = Settings()
        settings.reviewOpenMode = .final
        return settings
    }

    /// Creates the harness and shows its window.
    static func open(terminalApp: TerminalApp) -> ReviewHarness {
        let harness = ReviewHarness(terminalApp: terminalApp)
        harness.show()
        return harness
    }

    func show() {
        coordinator.start()
        Task { await build() }
    }

    private func build() async {
        guard !ReviewGroupSample.states.contains(state) else {
            await ReviewGroupSample.show(state, root: root, store: store, center: center, review: review)
            return
        }
        do {
            try await makeRepository()
        } catch {
            Self.log.error("Review harness repository failed", error: error)
            return
        }
        await store.start(launchDirectory: nil)
        if state.hasPrefix("ask") {
            let project = root.appending(path: "drakkar", directoryHint: .isDirectory)
            let copy = project.appending(path: ".worktrees/fix-reattach", directoryHint: .isDirectory)
            await AskHarnessSample.keep(askConversations(copy: copy), project: project, client: hostClient)
        }
        guard let project = await store.open(root.appending(path: "drakkar", directoryHint: .isDirectory)) else {
            return
        }
        await settle()
        if let shell = project.tabs.first { project.tabState.split(.sideBySide, kind: .shell, in: shell) }
        if state != "mainnoclaude" { project.tabState.newTab(.claude) }
        for name in ["fix-reattach", "ring-buffer", "docs-update"] {
            guard let workspace = project.workspaces.first(where: { $0.folderName == name }) else { continue }
            project.tabState.open(workspace)
            await settle(0.4)
        }
        if state == "sendmany" { addSecondAgent(to: project) }
        await settle()
        injectStatus(project)
        await apply(state, to: project)
    }

    /// `sendmany`: a second claude tab on your branch, the two named tests and api-docs.
    private func addSecondAgent(to project: ProjectStore) {
        guard let first = project.mainTabs.first(where: { $0.agentPane != nil }) else { return }
        let second = project.tabState.newTab(.claude)
        project.tabState.rename(first, to: "tests")
        project.tabState.rename(second, to: "api-docs")
    }

    private func workspace(_ name: String, in project: ProjectStore) -> WorkspaceModel? {
        name == "main" ? project.main : project.workspaces.first { $0.folderName == name }
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func apply(_ state: String, to project: ProjectStore) async {
        let reviewStore = center.store(for: project)
        let target =
            [
                "main", "mainnotes", "mainnoclaude", "sendmany", "rollback", "rollbackmenu", "mergeddeleted", "tree",
                "treekeys", "treefolder", "statuses", "empty", "hunkhover", "hunkdone", "unversioned",
                "unversionedmenu", "compare",
            ].contains(state)
            ? "main" : (state == "ring" ? "ring-buffer" : "fix-reattach")
        let reviewed = (state == "merged" ? "docs-update" : target)
        guard let fix = workspace("fix-reattach", in: project), let shown = workspace(reviewed, in: project) else {
            return
        }
        reviewStore.review(shown)
        await settle()
        reviewStore.openFirstFile()
        await settle(0.3)
        addNotes(for: state, reviewed: reviewed, store: reviewStore)
        await settle(0.6)
        if await runFinish(state, store: reviewStore, fix: fix, project: project) { return }
        if await runChangedFiles(state, store: reviewStore) { return }
        switch state {
        case "notes":
            if let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }) {
                let pencils = views(of: ChromeButton.self, in: window.contentView).filter { $0.toolTip == "Edit note" }
                pencils.last?.onPress?()
            }
        case "endmenu":
            pressSplitMore()
        case "delete":
            await reviewStore.finish.beginDelete(fix)
        case "picker":
            pressTargetChip()
        case "gitlog":
            project.viewState.isGitLogOpen = true
        default:
            if state == "sendmany" { pressSplitMore() }
            leaveDraft(state, store: reviewStore)
            await showWorkspaceMenu(state, in: project)
            await rewriteNotedLines(state, store: reviewStore)
            await showAsk(in: project, fix: fix)
        }
        await pressInFileList(Self.treeKeys[state] ?? [])
    }

    /// The conversations the Ask states keep before the window opens.
    private func askConversations(copy: URL) -> [AskConversation] {
        switch state {
        case "ask-term": [AskHarnessSample.project(copy: copy)]
        case "ask-new": [AskHarnessSample.project(copy: copy), AskHarnessSample.review(copy: copy)]
        case "ask-none": []
        case "ask-long": [AskHarnessSample.longNames(copy: copy)]
        default: [AskHarnessSample.review(copy: copy)]
        }
    }

    /// Does `action` on `diff` every 2 s for 40 s.
    private func repeatForAShot(_ diff: DiffView, _ action: @escaping @MainActor (DiffView) -> Void) {
        Task { [weak diff] in
            for _ in 0..<20 {
                guard let diff else { return }
                action(diff)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// `ask`: the Ask panel beside the diff of daemon/conn.py, lines 52–53 selected; `ask-term`: the panel beside the
    /// tab of fix-reattach in Workspaces.
    private func showAsk(in project: ProjectStore, fix: WorkspaceModel) async {
        guard state.hasPrefix("ask") else { return }
        guard state != "ask-term" else {
            project.viewState.isChangesPanelShown = false
            if let tab = project.tabs(for: fix).first {
                project.tabState.activate(tab)
            }
            await settle(0.4)
            await AskHarnessSample.showPanel(of: project, typing: nil)
            return
        }
        guard let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }) else {
            return
        }
        await AskHarnessSample.showPanel(of: project, typing: nil)
        if state == "ask-none" { return }
        if state == "ask-new", let copy = project.ask.copy {
            project.ask.startNew(in: copy)
            return
        }
        let diff = views(of: DiffView.self, in: window.contentView).first { !$0.isHiddenOrHasHiddenAncestor }
        diff?.selectLines(from: .new(52), to: .new(53))
        await settle(0.3)
        if state == "ask-reading", let copy = project.ask.copy {
            project.ask.send(AskHarnessSample.reviewFollowUp, in: copy)
            return
        }
        await AskHarnessSample.showPanel(of: project, typing: AskHarnessSample.reviewFollowUp)
    }

    /// `wsmenu`: the context menu of `fresh`, a workspace without commits.
    private func showWorkspaceMenu(_ state: String, in project: ProjectStore) async {
        guard state == "wsmenu" else { return }
        await settle()
        let root = NSApp.windows.first(where: { $0.windowController is ProjectWindowController })?.contentView
        views(of: WorkspacesSidebar.self, in: root).first?.showMenu(forWorkspace: "fresh")
    }

    /// Shows your branch against origin/main, or opens the base list of the workspace under review.
    private func runCompare(_ state: String, store reviewStore: ReviewStore) {
        guard state == "comparemenu" else {
            reviewStore.compare(.sinceBase)
            return
        }
        if let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }) {
            views(of: ReviewCompareSwitch.self, in: window.contentView).first?.pressBase()
        }
    }

    /// Opens the Rollback dialog or the CHANGED FILES menu of the rollback states, runs the compare states or the block
    /// rollback states; false for any other state.
    private func runChangedFiles(_ state: String, store reviewStore: ReviewStore) async -> Bool {
        switch state {
        case "rollback":
            await reviewStore.beginRollback(.folder("daemon"))
        case "rollbackmenu", "unversionedmenu":
            let row = state == "rollbackmenu" ? "daemon/helper.py" : ReviewTreeRow.unversionedKey
            if let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }) {
                views(of: ReviewFileList.self, in: window.contentView).first?.showMenu(forRow: row)
            }
        case "compare", "comparemenu":
            runCompare(state, store: reviewStore)
        default:
            return await runBlockRollback(state, store: reviewStore)
        }
        return true
    }

    /// Shows ↶ on the last block of main's daemon/conn.py, or rolls that block back; false for any other state.
    private func runBlockRollback(_ state: String, store reviewStore: ReviewStore) async -> Bool {
        guard state == "hunkhover" || state == "hunkdone", let main = reviewStore.reviewedProject?.main else {
            return false
        }
        reviewStore.review(main, file: "daemon/conn.py")
        await settle()
        guard let block = reviewStore.selection?.diff.changeBlocks.last,
            let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }),
            let diff = views(of: DiffView.self, in: window.contentView).first(where: { !$0.isHiddenOrHasHiddenAncestor }
            )
        else { return true }
        let line = DiffLineID.new(block.new.lowerBound + 1)
        if state == "hunkhover" {
            diff.showRollbackHover(on: line)
            return true
        }
        diff.takeKeyboard()
        diff.placeCursor(on: line)
        // Time to find the window before the block goes; the notice then fades in 3 s.
        await settle(4)
        if let changes = reviewStore.changes {
            await reviewStore.rollBack([block], of: "daemon/conn.py", in: changes)
        }
        return true
    }

    /// Keys of the treekeys states: from Invoice.php to Plan.php, Providers, Providers closed,
    /// AiTaskService.php, and for treefolder back up to Providers.
    private static let treeKeys: [String: [TreeArrow]] = [
        "treekeys": [.down, .down, .left, .down],
        "treefolder": [.down, .down, .left, .down, .up],
    ]

    /// Runs the states that end a workspace (merge, push), the worktrees and line navigation states;
    /// false for any other state.
    private func runFinish(_ state: String, store reviewStore: ReviewStore, fix: WorkspaceModel, project: ProjectStore)
        async -> Bool
    {
        switch state {
        case "pushed":
            await reviewStore.finish.push(fix)
        case "merge", "mergemany":
            await reviewStore.finish.beginMerge(fix)
        case "mergemanyall":
            await reviewStore.finish.beginMerge(fix)
            await settle(0.4)
            press { $0.title == "Show all" }
        case "squash":
            await reviewStore.finish.beginMerge(fix)
            await settle(0.4)
            press { $0.title == "Squash" }
            press { $0.title == "Delete workspace after merge" }
        case "conflict", "resolve", "conflicts", "conflicts-deleted", "conflicts-binary", "conflicts-replace",
            "conflicts-rebase", "conflicts-done", "stopped", "stopped-rebase", "stopped-menu", "stopped-sidebar":
            await resolveMyself(state, store: reviewStore, fix: fix, project: project)
        case "merged", "mergeddeleted":
            guard let docs = workspace("docs-update", in: project) else { return true }
            await reviewStore.finish.beginMerge(docs)
            await reviewStore.finish.runMerge(.mergeCommit, deleteAfter: state == "mergeddeleted")
        default:
            return await runWorktrees(state, store: reviewStore, fix: fix, project: project)
        }
        return true
    }

    /// Runs the states of the worktrees blocks: Delete with agent copies, Review of a copy or an external
    /// worktree, the first push of `ws-5`; false for any other state.
    private func runWorktrees(
        _ state: String,
        store reviewStore: ReviewStore,
        fix: WorkspaceModel,
        project: ProjectStore
    ) async -> Bool {
        switch state {
        case "deletecopy", "deletebusy":
            await reviewStore.finish.beginDelete(fix)
        case "deletedkept":
            guard let ring = workspace("ring-buffer", in: project) else { return true }
            await reviewStore.finish.beginDelete(ring)
            await settle(0.4)
            await reviewStore.finish.runDelete(
                choice: RemovalChoice(confirmedLosingWork: true, confirmedBusy: true, deleteBranch: .ifMerged)
            )
        case "pushname", "pushtaken":
            await firstPush(state, store: reviewStore, project: project)
        case "find":
            await openFind()
        default:
            return reviewCopy(state, store: reviewStore, project: project) || runNavigation(state, store: reviewStore)
                || showMergeEditor(state)
        }
        return true
    }

    /// `find`: ⌘F in the diff of daemon/conn.py, `daemon` typed and ↵ pressed once.
    private func openFind() async {
        guard let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }),
            let diff = views(of: DiffView.self, in: window.contentView).first(where: {
                !$0.isHiddenOrHasHiddenAncestor
            })
        else { return }
        diff.takeKeyboard()
        diff.tryToPerform(#selector(EditorMenuCommands.findInFile(_:)), with: nil)
        await settle(0.2)
        let caret = NSRange(location: NSNotFound, length: 0)
        (window.firstResponder as? NSTextView)?.insertText("daemon", replacementRange: caret)
        await settle(0.4)
        window.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// The conflict states: Can't merge cleanly, with Resolve myself once main has no changes of its own;
    /// Conflicts on the merge of main into fix-reattach, on the rebase onto main, and with every file resolved;
    /// the `stopped` states, Conflicts closed halfway.
    private func resolveMyself(
        _ state: String,
        store reviewStore: ReviewStore,
        fix: WorkspaceModel,
        project: ProjectStore
    ) async {
        guard !state.hasPrefix("stopped") else {
            await leaveStopped(state, store: reviewStore, fix: fix, project: project)
            return
        }
        await reviewStore.finish.beginMerge(fix)
        await reviewStore.finish.runMerge(state == "conflicts-rebase" ? .rebase : .mergeCommit, deleteAfter: false)
        guard state != "conflict", state != "resolve" else { return }
        // Its claude waits for a permission here: going on anyway, as after the question.
        await reviewStore.conflicts.resolveMyself(anyway: true)
        switch state {
        case "conflicts-deleted":
            await settle(0.4)
            selectConflict("daemon/helper.py")
            return
        case "conflicts-binary":
            await settle(0.4)
            selectConflict("assets/Drakkar.icns")
            return
        case "conflicts-replace":
            // Changed after the stop, as by its agent: Accept writes over work no side keeps, so it asks.
            let icns = fix.path.appending(path: "assets/Drakkar.icns")
            try? Data("icns\u{0}\u{1}\u{2}edited".utf8).write(to: icns)
            await settle(0.4)
            selectConflict("assets/Drakkar.icns")
            await settle(0.4)
            press { $0.title == "Accept main" }
            return
        case "conflicts-done":
            break
        default:
            return
        }
        await resolve(.choose(.delete), "daemon/helper.py", store: reviewStore)
        await resolve(.choose(.accept(.branch)), "assets/Drakkar.icns", store: reviewStore)
        await reviewStore.conflicts.openMergeEditor("daemon/conn.py")
        guard case .conflicts(let facts) = reviewStore.dialog, let input = facts.editor else { return }
        await reviewStore.conflicts.applyMerge(input.left.joined(separator: "\n"))
    }

    /// Resolves the conflict at `path` of the open Conflicts with `resolve`, without the question it may ask.
    private func resolve(_ resolve: ConflictsResolve, _ path: String, store reviewStore: ReviewStore) async {
        guard let choice = await reviewStore.conflicts.conflictsChoice(resolve, paths: [path]) else { return }
        await reviewStore.conflicts.resolveConflicts(choice)
    }

    /// Clicks the row of Conflicts that lists `path`.
    private func selectConflict(_ path: String) {
        guard let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }),
            let row = views(of: NSView.self, in: window.contentView).first(where: {
                $0.accessibilityRole() == .row && $0.accessibilityLabel() == path
            })
        else { return }
        let click = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )
        if let click { row.mouseDown(with: click) }
    }

    /// The states of a workspace left with a merge or rebase stopped halfway: Conflicts closed, Review with the
    /// bar and a grey Merge (`stopped`, `stopped-rebase`), the menu of its Merge (`stopped-menu`), its yellow row
    /// in the Workspaces sidebar (`stopped-sidebar`).
    private func leaveStopped(
        _ state: String,
        store reviewStore: ReviewStore,
        fix: WorkspaceModel,
        project: ProjectStore
    ) async {
        await reviewStore.finish.beginMerge(fix)
        await reviewStore.finish.runMerge(state == "stopped-rebase" ? .rebase : .mergeCommit, deleteAfter: false)
        await reviewStore.conflicts.resolveMyself(anyway: true)
        await resolve(.choose(.delete), "daemon/helper.py", store: reviewStore)
        reviewStore.closeDialog()
        await settle(0.4)
        switch state {
        case "stopped-menu": pressSplitMore()
        case "stopped-sidebar": project.viewState.isChangesPanelShown = false
        default: break
        }
    }

    /// The `merge-editor` states: the Merge… editor over the window, on a sample file; false for any other state.
    private func showMergeEditor(_ state: String) -> Bool {
        guard let presses = Self.mergeEditorPresses[state] else { return false }
        if let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }) {
            MergeEditorSample.show(
                in: window,
                pressing: presses,
                longLines: state == "merge-editor-long",
                scrollsToEnd: state == "merge-editor-simple"
            )
        }
        return true
    }

    /// The buttons each Merge… editor state presses after opening it.
    private static let mergeEditorPresses: [String: [String]] = [
        "merge-editor": [],
        "merge-editor-all": ["»« All", "Expand unchanged"],
        "merge-editor-ask": ["»« All", "Apply"],
        "merge-editor-long": [],
        "merge-editor-simple": ["Resolve simple"],
        // After »« All only the conflicts are left to take: the first Accept into Result in the subviews' order is
        // the left side of the first one.
        "merge-editor-half": ["»« All", "Accept into Result"],
        "merge-editor-taken": ["»« All", "Accept into Result", "Append to Result"],
    ]

    /// Reviews the agent's copy with work or the external worktree; false for any other state.
    private func reviewCopy(_ state: String, store reviewStore: ReviewStore, project: ProjectStore) -> Bool {
        switch state {
        case "copyreview":
            guard
                let copy = project.agentWorktrees.values.flatMap(\.self).first(where: { $0.folderName == "agent-7c02" })
            else { return true }
            reviewStore.review(copy)
        case "external":
            guard let external = project.externalWorktrees.first else { return true }
            reviewStore.review(external)
        default:
            return false
        }
        return true
    }

    /// Opens Push branch for the unnamed `ws-5`.
    private func firstPush(_ state: String, store reviewStore: ReviewStore, project: ProjectStore) async {
        guard let unnamed = project.workspaces.first(where: { $0.folderName == "ws-5" }) else { return }
        reviewStore.review(unnamed)
        await settle(0.6)
        hooks.perform(.pushWorkspace(project, unnamed))
    }

    /// Runs the keyboard navigation states on `daemon/conn.py`; false for any other state.
    private func runNavigation(_ state: String, store reviewStore: ReviewStore) -> Bool {
        let states = ["linetree", "cursor", "range", "linemenu", "copied", "rangenote", "rangenoted"]
        guard states.contains(state),
            let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }),
            let diff = views(of: DiffView.self, in: window.contentView).first(where: { !$0.isHiddenOrHasHiddenAncestor }
            )
        else { return false }
        // Copies stay in the harness: the user's clipboard is not touched.
        diff.pasteboard = NSPasteboard.withUniqueName()
        diff.takeKeyboard()
        guard state != "cursor", state != "linetree" else {
            diff.placeCursor(on: .new(48))
            if state == "linetree", let list = views(of: ReviewFileList.self, in: window.contentView).first {
                list.takeKeyboard()
            }
            return true
        }
        diff.selectLines(from: .old(46), to: .new(49))
        switch state {
        case "linemenu":
            // The window losing the keyboard closes the menu.
            repeatForAShot(diff) { $0.showLineMenu() }
        case "copied":
            // The notice fades in 3 s: pick and copy again for a while so a screenshot finds it.
            repeatForAShot(diff) {
                $0.selectLines(from: .old(46), to: .new(49))
                $0.copyReference()
            }
        case "rangenote": diff.askNote()
        case "rangenoted":
            if let pick = diff.pick, let place = reviewStore.changes?.notesPlace {
                reviewStore.notebook.addRangeNote(
                    pick.excerpt,
                    block: pick.block,
                    rowLine: 49,
                    onRemovedLine: false,
                    text: "Spawn through the helper we already have, not a second Popen path.",
                    at: place
                )
            }
            diff.placeCursor(on: .new(49))
        default: break
        }
        return true
    }

    /// `outdated`: a note on lines 47–49 of daemon/conn.py, then the agent writes a line above them and
    /// rewrites `hello(…)` and the return of `attach`, so two notes are on changed lines.
    private func rewriteNotedLines(_ state: String, store reviewStore: ReviewStore) async {
        guard state == "outdated" else { return }
        let rows = [
            "        argv = ['ssh', self.host, 'drakkar-daemon', '--stdio']",
            "        self._daemon = DaemonClient.spawn(argv)",
            "        self._daemon.hello(version=PROTOCOL_VERSION)",
        ]
        let excerpt = DiffExcerpt(
            path: "daemon/conn.py",
            rows: rows.enumerated().map { DiffExcerpt.Row(kind: .added, text: $1, line: 47 + $0) }
        )
        guard let place = reviewStore.changes?.notesPlace else { return }
        reviewStore.notebook.addRangeNote(
            excerpt,
            block: excerpt.block(asDiff: true, newFileLines: nil),
            rowLine: 49,
            onRemovedLine: false,
            text: "Spawn through the helper we already have, not a second Popen path.",
            at: place
        )
        let file = root.appending(path: "drakkar/.worktrees/fix-reattach/daemon/conn.py")
        guard var text = try? String(contentsOf: file, encoding: .utf8) else { return }
        text = text.replacingOccurrences(of: rows[0], with: "        log.debug('open %s', self.host)\n" + rows[0])
        text = text.replacingOccurrences(
            of: "self._daemon.hello(version=PROTOCOL_VERSION)",
            with: "self._daemon.handshake(PROTOCOL_VERSION, timeout=5)"
        )
        text = text.replacingOccurrences(
            of: "            return self._attached[session_id]",
            with: "            return self._reattach(session_id)"
        )
        try? text.write(to: file, atomically: true, encoding: .utf8)
        reviewStore.reload()
        await settle()
    }

    /// A note draft on line 10 of tests/test_daemon.py; `draftback` shows that file again.
    private func leaveDraft(_ state: String, store reviewStore: ReviewStore) {
        guard state == "drafts" || state == "draftback" else { return }
        let row = "    assert c.attach(\"s\") is c.attach(\"s\")"
        let place = NoteDraft.Place(line: 10, onRemovedLine: false, rowText: row)
        let text = "Check the session id too, not only that reattach returned"
        guard let changes = reviewStore.changes else { return }
        reviewStore.notebook.keepDraft(
            NoteDraft(place: place, text: text),
            inFile: "tests/test_daemon.py",
            at: changes.notesPlace
        )
        guard state == "draftback" else { return }
        // Coming back from the diff, as with a click on the file: the editor takes the keyboard.
        if let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }) {
            views(of: DiffView.self, in: window.contentView).first { !$0.isHiddenOrHasHiddenAncestor }?.takeKeyboard()
        }
        reviewStore.select("tests/test_daemon.py")
    }

    /// Three notes on fix-reattach: two in daemon/conn.py, one in tests/test_daemon.py.
    private func addBoardNotes(_ reviewStore: ReviewStore) {
        reviewStore.addNote(
            path: "daemon/conn.py",
            line: 47,
            onRemovedLine: false,
            code: "        argv = ['ssh', self.host, 'drakkar-daemon', '--stdio']",
            text: "Take the daemon command from settings instead of hardcoding drakkar-daemon."
        )
        reviewStore.addNote(
            path: "daemon/conn.py",
            line: 53,
            onRemovedLine: false,
            code: "            return self._attached[session_id]",
            text: "If the ssh master dropped, reconnect once before failing the attach."
        )
        reviewStore.addNote(
            path: "tests/test_daemon.py",
            line: 3,
            onRemovedLine: false,
            code: "",
            text: "Also test a second attach after the reconnect."
        )
    }

    /// The notes on fix-reattach, unless the state has none, and a note on main for its states.
    private func addNotes(for state: String, reviewed: String, store reviewStore: ReviewStore) {
        if reviewed == "fix-reattach", state != "nonotes" { addBoardNotes(reviewStore) }
        if ["mainnotes", "mainnoclaude", "sendmany"].contains(state) { addMainNote(reviewStore) }
    }

    /// A note on your branch's uncommitted change in daemon/__init__.py.
    private func addMainNote(_ reviewStore: ReviewStore) {
        reviewStore.addNote(
            path: "daemon/__init__.py",
            line: 1,
            onRemovedLine: false,
            code: "VERSION = 1",
            text: "Read the version from the package metadata instead."
        )
    }

    /// Sends the hook events that give the agents their statuses and titles.
    private func injectStatus(_ project: ProjectStore) {
        for tab in project.tabs {
            guard let pane = tab.agentPane else { continue }
            let name = project.workspace(of: tab).folderName
            // sendmany's api-docs asks; its tests works on.
            let asks = state == "sendmany" && tab.customTitle == "api-docs"
            let session = pane.sessionID ?? UUID().uuidString
            let title = name == "fix-reattach" ? "Fix reattach after ssh drop" : nil
            func send(_ event: ClaudeHookEvent.Name, tool: String? = nil) {
                store.handle(
                    ClaudeHookEvent(
                        name: event,
                        sessionID: session,
                        agentID: pane.agentID,
                        toolName: tool,
                        sessionTitle: title
                    )
                )
            }
            send(.sessionStart)
            send(.userPromptSubmit)
            switch name {
            // A rebase is refused while the workspace's agent works: its turn has ended for conflicts-rebase.
            case _ where asks:
                send(.permissionRequest, tool: "Bash: npm run docs")
            case "fix-reattach" where state != "conflicts-rebase" && state != "stopped-rebase":
                send(.permissionRequest, tool: "Bash: python3 -m pytest")
            case "fix-reattach", "docs-update": send(.stop)
            default: break
            }
        }
    }

    private func press(where matches: (ChromeButton) -> Bool) {
        guard let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }) else {
            return
        }
        for button in views(of: ChromeButton.self, in: window.contentView)
        where !button.isHiddenOrHasHiddenAncestor && matches(button) {
            button.onPress?()
            return
        }
        let click = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )
        for box in views(of: Checkbox.self, in: window.contentView)
        where box.accessibilityLabel() == "Delete workspace after merge" {
            if let click { box.mouseDown(with: click) }
        }
    }

    private enum TreeArrow {
        case up, down, left

        var keyCode: UInt16 {
            switch self {
            case .up: 126
            case .down: 125
            case .left: 123
            }
        }

        var character: Int {
            switch self {
            case .up: NSUpArrowFunctionKey
            case .down: NSDownArrowFunctionKey
            case .left: NSLeftArrowFunctionKey
            }
        }
    }

    /// Gives CHANGED FILES the keyboard and sends it arrow keys through the harness's own window.
    private func pressInFileList(_ keys: [TreeArrow]) async {
        guard !keys.isEmpty,
            let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }),
            let list = views(of: ReviewFileList.self, in: window.contentView).first
        else { return }
        list.takeKeyboard()
        for key in keys {
            let character = UnicodeScalar(key.character).map { String(Character($0)) } ?? ""
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.numericPad, .function],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: character,
                charactersIgnoringModifiers: character,
                isARepeat: false,
                keyCode: key.keyCode
            )
            if let event { window.sendEvent(event) }
            await settle(0.3)
        }
    }

    private func pressTargetChip() {
        guard let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }) else {
            return
        }
        let chip = views(of: ReviewTargetChip.self, in: window.contentView).first { !$0.isHiddenOrHasHiddenAncestor }
        chip?.onPress?()
    }

    private func pressSplitMore() {
        guard let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }) else {
            return
        }
        let split = views(of: FooterSplitButton.self, in: window.contentView).first { !$0.isHiddenOrHasHiddenAncestor }
        split?.more.onPress?()
    }

    private func settle(_ seconds: Double = 1.2) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    // MARK: - Repository

    private func makeRepository() async throws {
        let request = ProcessRequest(
            executable: "/bin/zsh",
            arguments: ["-c", Self.script],
            environment: ["DEMO": root.path(percentEncoded: false), "STATE": state.hasPrefix("tree") ? "tree" : state]
        )
        let result = try await runner.run(request)
        if result.status != 0 {
            Self.log.error("Demo script: \(String(bytes: result.stderr, encoding: .utf8) ?? "")")
        }
    }

    /// Builds `$DEMO/drakkar` with an `origin`, three workspaces and uncommitted changes in main.
    private static let script = #"""
        set -e
        RESOLVE=0
        case "$STATE" in resolve|conflicts*|stopped*) RESOLVE=1;; esac
        # Only a folder this script made, or an empty one: DRAKKAR_DEMO_ROOT may name a real repository.
        if [ -n "$(ls -A "$DEMO" 2>/dev/null)" ] && [ ! -e "$DEMO/.drakkar-harness" ]; then
          echo "Not a harness folder, left as is: $DEMO" >&2; exit 1
        fi
        rm -rf "$DEMO"; mkdir -p "$DEMO"; touch "$DEMO/.drakkar-harness"; cd "$DEMO"
        printf '#!/bin/sh\nprintf "\\033[38;5;173m✻\\033[0m claude (stand-in)\\n> "\nexec cat\n' > fake-claude.sh
        chmod +x fake-claude.sh
        git init -q --bare origin.git
        git init -q -b main drakkar; cd drakkar
        git config user.email demo@drakkar.dev; git config user.name Demo
        mkdir -p daemon docs tests
        {
          echo '"""Connections to the hosts the daemon talks to."""'
          echo 'import subprocess'
          echo 'from subprocess import PIPE'
          echo ''
          for i in {5..35}; do echo "# connection helper notes, line $i"; done
          echo 'class Connection:'
          echo '    """One ssh connection to a host, shared by its sessions."""'
          echo ''
          echo '    PROTOCOL = 2'
          echo ''
          echo '    def __init__(self, host: str) -> None:'
          echo '        self.host = host'
          echo '        self._proc = None'
          echo ''
          echo '    def open(self) -> None:'
          echo "        argv = ['ssh', self.host, 'python3', '-', '--helper']"
          echo '        self._proc = subprocess.Popen(argv, stdin=PIPE, stdout=PIPE)'
          echo ''
          echo '    def attach(self, session_id: str) -> Session:'
          echo "        session = self._daemon.call('attach', id=session_id)"
          echo '        self._attached[session_id] = session'
          echo '        return session'
          echo ''
          echo '    def close(self) -> None:'
          echo '        # sessions keep running on the host'
          echo '        pass'
        } > daemon/conn.py
        printf 'def helper():\n    return 1\n' > daemon/helper.py
        printf '' > daemon/__init__.py
        printf 'from daemon.conn import Connection\n\n\ndef test_open():\n    assert Connection("h").host == "h"\n' > tests/test_daemon.py
        printf '# Plan\n\n- remote workspaces\n- ring buffer\n' > docs/plan.md
        printf '# Drakkar\n\nA native macOS workspace for coding agents.\n' > README.md
        printf '.venv/\n' > .gitignore
        if [ "$STATE" = tree ]; then
          mkdir -p app/Domains/Ai/Billing app/Domains/Ai/Providers app/Http
          for f in AiTaskService Billing/Invoice Billing/Plan Providers/Claude; do
            printf '<?php\n\nclass %s\n{\n}\n' "${f:t}" > "app/Domains/Ai/$f.php"
          done
          printf '<?php\n\nclass Kernel\n{\n}\n' > app/Http/Kernel.php
        fi
        if [ $RESOLVE = 1 ]; then mkdir -p assets; printf 'icns\x00\x01\x02base' > assets/Drakkar.icns; fi
        git add -A; git commit -qm 'Initial daemon'
        git remote add origin "$DEMO/origin.git"; git push -q -u origin main; git remote set-head origin main
        for ws in fix-reattach ring-buffer docs-update; do
          git worktree add -q .worktrees/$ws -b worktree-$ws main
        done
        if [ "$STATE" = wsmenu ]; then git worktree add -q .worktrees/fresh -b worktree-fresh main; fi
        echo '.worktrees/' >> .git/info/exclude
        if [ "$STATE" = external ]; then
          git worktree add -q ../wip-auth -b wip-auth main
          ( cd ../wip-auth; echo 'Sign in with ssh keys.' >> README.md; git commit -qam 'docs: auth notes' )
        fi
        if [ "$STATE" = pushname ] || [ "$STATE" = pushtaken ]; then
          git worktree add -q .worktrees/ws-5 -b ws-5 main
          ( cd .worktrees/ws-5; echo 'Login redirect.' >> README.md; git commit -qam 'Redirect after login' )
          if [ "$STATE" = pushtaken ]; then git push -q origin main:refs/heads/feature/ws-5; fi
        fi
        cd .worktrees/fix-reattach
        python3 - <<'EOF'
        p = 'daemon/conn.py'
        s = open(p).read()
        s = s.replace("        self._proc = None\n", "        self._daemon: DaemonClient | None = None\n        self._attached: dict[str, Session] = {}\n")
        s = s.replace("        argv = ['ssh', self.host, 'python3', '-', '--helper']\n        self._proc = subprocess.Popen(argv, stdin=PIPE, stdout=PIPE)\n", "        argv = ['ssh', self.host, 'drakkar-daemon', '--stdio']\n        self._daemon = DaemonClient.spawn(argv)\n        self._daemon.hello(version=PROTOCOL_VERSION)\n")
        s = s.replace("    def attach(self, session_id: str) -> Session:\n", "    def attach(self, session_id: str) -> Session:\n        if session_id in self._attached:\n            return self._attached[session_id]\n")
        open(p, 'w').write(s)
        EOF
        if [ $RESOLVE = 1 ]; then
          printf 'def helper():\n    return 3\n' > daemon/helper.py
          printf 'icns\x00\x01\x02reattach' > assets/Drakkar.icns
        fi
        git commit -qam 'fix(conn): reattach to live sessions after ssh drop'
        printf '\n\ndef test_reattach_returns_same_session():\n    c = Connection("h")\n    assert c.attach("s") is c.attach("s")\n' >> tests/test_daemon.py
        printf 'from daemon.conn import Connection\n' > daemon/session.py
        git add -A; git commit -qm 'test(daemon): reattach returns the same session'
        if [ "$STATE" = mergemany ] || [ "$STATE" = mergemanyall ]; then
          for i in {1..38}; do git commit -q --allow-empty -m "Reattach step $i: keep the session after a drop"; done
        fi
        if [ $RESOLVE = 0 ]; then echo 'print("scratch")' > scratch.py; fi
        cd ../ring-buffer
        { for i in {1..62}; do echo "# ring buffer line $i"; done } > daemon/ring_buffer.py
        git add -A; git commit -qm 'feat(daemon): ring buffer for pane output'
        echo 'pending' > tests_ring_buffer.txt
        cd ../docs-update
        printf '# Plan\n\n- remote workspaces over ssh\n- ring buffer for pane output\n- docs for review\n' > docs/plan.md
        printf '# Drakkar\n\nA native macOS workspace for coding agents.\nEvery pane is a real terminal.\n' > README.md
        git commit -qam 'docs: plan for remote workspaces'
        cd ../..
        sed -i '' 's/        self._proc = None/        self._proc: subprocess.Popen | None = None/' daemon/conn.py
        if [ $RESOLVE = 1 ]; then
          rm daemon/helper.py
          printf 'icns\x00\x01\x02main' > assets/Drakkar.icns
        fi
        git commit -qam 'conn: type the helper process'
        if [ "$STATE" = deletecopy ] || [ "$STATE" = deletebusy ] || [ "$STATE" = copyreview ]; then
          ( cd .worktrees/fix-reattach
            git worktree add -q .claude/worktrees/agent-31c0 -b worktree-agent-31c0
            git worktree add -q .claude/worktrees/agent-7c02 -b worktree-agent-7c02
            cd .claude/worktrees/agent-7c02
            printf 'def retry():\n    return 3\n' > daemon/retry.py
            git add -A; git commit -qm 'daemon: retry the attach'
            echo 'draft' > notes.txt
            if [ "$STATE" = deletebusy ]; then nohup sleep 120 >/dev/null 2>&1 & echo $! > "$DEMO/busy.pid"; fi )
        fi
        if [ "$STATE" != empty ] && [ $RESOLVE = 0 ]; then
          printf 'class Session:\n    pass\n' > daemon/session.py
          printf 'def helper():\n    return 2\n' > daemon/helper.py
          echo 'VERSION = 1' > daemon/__init__.py
        fi
        if [ "$STATE" = tree ]; then
          for f in AiTaskService Billing/Invoice Billing/Plan Providers/Claude; do
            printf '    public function run(): void\n    {\n    }\n' >> "app/Domains/Ai/$f.php"
          done
          printf '// routes\n' >> app/Http/Kernel.php
          mkdir -p tests/Unit/Ai
          printf '<?php\n\nclass Codex\n{\n}\n' > app/Domains/Ai/Providers/Codex.php
          printf '<?php\n\nclass AiTaskServiceTest\n{\n}\n' > tests/Unit/Ai/AiTaskServiceTest.php
        fi
        if [ "$STATE" = rollback ] || [ "$STATE" = rollbackmenu ]; then
          git add daemon/session.py
          echo 'print("scratch")' > scratch.py
        fi
        if [ "$STATE" = hunkhover ] || [ "$STATE" = hunkdone ]; then
          python3 - <<'EOF'
        p = 'daemon/conn.py'
        s = open(p).read()
        s = s.replace("        argv = ['ssh', self.host, 'python3', '-', '--helper']\n", "        argv = ['ssh', self.host, 'drakkar-daemon', '--stdio']\n")
        s = s.replace("    def attach(self, session_id: str) -> Session:\n", "    def attach(self, session_id: str) -> Session:\n        if session_id in self._attached:\n            return self._attached[session_id]\n")
        open(p, 'w').write(s)
        EOF
        fi
        if [ "$STATE" = unversioned ] || [ "$STATE" = unversionedmenu ]; then
          mkdir -p fixtures notes
          echo '{}' > fixtures/session.json
          echo '{}' > fixtures/hooks.json
          echo '# notes' > notes/todo.md
          echo 'print("scratch")' > scratch.py
        fi
        if [ "$STATE" = statuses ]; then
          printf 'def staged():\n    return 3\n' > daemon/staged.py
          git add daemon/staged.py
          git rm -q docs/plan.md
          git mv tests/test_daemon.py tests/test_connection.py
        fi
        """#
}

// MARK: - Stand-in services

struct HarnessLocator: AgentLocator {
    let lookupDescription: String
    let program: URL

    /// Asks the program for its version and sign-in, for a stand-in that answers as the real one does.
    let asked: (any AgentLocator)?

    init(program: URL, command: String, asked: (any AgentLocator)? = nil) {
        self.program = program
        self.asked = asked
        lookupDescription = LoginShellAgentLocator.lookupDescription(of: command)
    }

    init(claude: URL) {
        self.init(program: claude, command: "claude")
    }

    func locate(configuredPath: String?) async -> AgentLocation {
        // As the real one: a path in Settings that names no program means no agent.
        if let configuredPath, !FileManager.default.isExecutableFile(atPath: configuredPath) {
            return .notFound(configuredPath: configuredPath)
        }
        // A program set in Settings runs, as with the real one: a scenario's own stand-in, or the replayed sessions
        // of site-shots and promo (ReplayClaude).
        return .found(configuredPath.map { URL(filePath: $0) } ?? program)
    }

    func version(of program: URL) async -> String? { await asked?.version(of: program) }

    func isSignedIn(_ program: URL) async -> Bool? { await asked?.isSignedIn(program) }

    func forget() async {}
}

struct HarnessHookServer: HookServer {

    func start() async throws(HookServerError) -> HookEndpoint {
        HookEndpoint(url: URL(string: "http://127.0.0.1:9/hook") ?? URL(filePath: "/"), token: "demo")
    }

    func stop() async {}
    func provideMCPTools(_ handler: any MCPToolHandler) async {}
}

struct HarnessSessions: SessionStore {
    func sessions(in scope: SessionScope) async -> [SessionSummary] { [] }
    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> { AsyncStream { _ in } }
    func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem] { [] }
    func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        AsyncThrowingStream { _ in }
    }
    func liveSessions() async -> [AgentPresence] { [] }
    func liveSessionUpdates() -> AsyncStream<[AgentPresence]> { AsyncStream { _ in } }
    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {}
    func hasTranscript(ofSession sessionID: String) async -> Bool? { false }
}

actor HarnessSettings: SettingsStore {
    private var settings: Settings

    init(_ settings: Settings) {
        self.settings = settings
    }

    func load() async -> Settings { settings }
    func save(_ settings: Settings) async throws(PersistenceError) { self.settings = settings }
    func changes() async -> AsyncStream<Settings> { AsyncStream { _ in } }
}

struct HarnessAppState: AppStateStore {
    func load() async throws(PersistenceError) -> AppState? { nil }
    func save(_ state: AppState) async throws(PersistenceError) {}
}
#endif
