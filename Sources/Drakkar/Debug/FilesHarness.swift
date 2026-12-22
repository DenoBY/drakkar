#if DEBUG
import AppKit
import DrakkarHost
import DrakkarHostDarwin
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// The Files panel and file tabs on a real repository, in the states listed below.
///
/// Run with `DRAKKAR_HARNESS=files`, `DRAKKAR_DEMO_ROOT=<a git repository with a
/// .worktrees/fix-reattach worktree>`, `DRAKKAR_SUPPORT_DIR=<scratch folder>` and
/// `DRAKKAR_HARNESS_STATE=<state>`: editor, notabs, changes, scrolled, lsp, link (⌘ held over
/// `reconnect`: the definition link), quick, quickexcluded (Include
/// excluded ticked), find, findempty, findbar, replace, conflict, deleted, diff (Show difference: Merge… with the
/// places only the agent changed, added to or deleted and the one only you changed taken, two both changed waiting),
/// diff-chosen (diff with your side taken in one place both changed and the agent's in the other), savefailed, unsaved (edits in two tabs, autosave off), gitlog, gitlog-nosidebar, editormenu, endline, findclose (Esc after
/// findbar), selection (a selection made backwards), treemenu (the tree
/// focused, a folder's menu open), mdeditor, mdsplit, mdpreview (README.md in Editor, Split or Preview), markers,
/// markers-merge (the worktree stopped in a rebase with conflicts in conn.py: Merge… of the bar over it, open),
/// serveroff (the project's language servers not allowed yet: the question under the tabs),
/// serversettings (Workspace settings once they are allowed: the Revoke line), picture (`assets/logo.png` of the
/// worktree under its zoom control), tree-deep (the tree four levels deep,
/// to `daemon/proto/v1/frames.py`, which the worktree must hold beside `daemon/proto/codec.py`), ask (the Ask panel
/// in the Files slot on a conversation about conn.py, its lines 54–56 selected and a follow-up typed).
/// `DRAKKAR_WINDOW_WIDTH=<points>` sets the window's width, for the narrow status bar.
@MainActor
final class FilesHarness {
    private let store: AppStore
    private let coordinator: WindowCoordinator
    private let hooks = WindowHooks()
    private let provider: FilesWorkAreaProvider
    private let gitFeature: GitFeature
    private let root: URL
    private let state: String
    /// This Mac's host, which keeps the `ask` state's conversation.
    private let hostClient: HostClient

    init(terminalApp: TerminalApp) {
        let environment = ProcessInfo.processInfo.environment
        root = URL(filePath: environment["DRAKKAR_DEMO_ROOT"] ?? NSTemporaryDirectory() + "drakkar-files-demo")
        state = environment["DRAKKAR_HARNESS_STATE"] ?? "editor"
        let support = AppSupportFolder(
            url: URL(filePath: environment["DRAKKAR_SUPPORT_DIR"] ?? NSTemporaryDirectory() + "drakkar-files-support")
        )
        let runner = SystemProcessRunner()
        let appState = FileAppStateStore(folder: support)
        // The demo root is the repository the window shows: homes there would turn up in its tree and changes.
        let homes = SandboxHomes(root: support.url)
        let trash = FileFlowStore.trash(into: support.url.appending(path: "Trash", directoryHint: .isDirectory))
        let (thisMac, thisMacHooks) = AppDelegate.makeThisMacEngine(
            trash: { _ = try trash($0) },
            storage: ThisMacHost.storage(in: support),
            claude: homes.claude,
            home: homes.home,
            ask: AskHarnessSample.parts
        )
        let git = HostGitClient(client: thisMac.client)
        let watcher = SystemFileWatcher(folders: FSEventsWatcher())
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
                    locator: LoginShellClaudeLocator(runner: runner),
                    writeHookFiles: { endpoint, _ in
                        HookFiles(
                            settings: try ThisMacHost.writeAgentFiles(for: endpoint, in: support, shim: nil).settings
                        )
                    }
                )
            ]),
            hookServer: LocalHookServer(receiver: thisMacHooks),
            sessions: HostSessionStore(client: thisMac.client),
            settings: FileSettingsStore(folder: support),
            appState: appState,
            notifier: SilentNotifier(),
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
        hostClient = thisMac.client
        let pool = TerminalPool(app: terminalApp, store: store, files: LocalMacFiles())
        let locator = LanguageServerLocator.standard()
        let files = HostProjectFiles(client: thisMac.client)
        let machine = HostLanguageServers(client: thisMac.client)
        provider = FilesWorkAreaProvider(
            services: FilesServices(
                files: files,
                languageServers: { root in
                    LanguageServerPool(
                        repositoryRoot: root.path(percentEncoded: false),
                        locator: locator,
                        machine: machine,
                        files: files
                    )
                }
            ),
            videoCopies: TemporaryVideos(),
            hooks: hooks
        )
        gitFeature = GitFeature(
            services: GitScreenServices(details: git, files: HostProjectFiles(client: thisMac.client)),
            hooks: hooks
        )
        coordinator = WindowCoordinator(store: store, pool: pool, hooks: hooks)
        var parts = WindowParts.none
        parts.files = provider
        parts.git = gitFeature
        parts.tabContent = gitFeature.tabContent
        parts.windows = coordinator
        hooks.install(parts)
    }

    /// Creates the harness and shows its window.
    static func open(terminalApp: TerminalApp) -> FilesHarness {
        let harness = FilesHarness(terminalApp: terminalApp)
        harness.show()
        return harness
    }

    func show() {
        coordinator.start()
        Task { await build() }
    }

    private func build() async {
        await store.start(launchDirectory: nil)
        if state == "ask" {
            let copy = root.appending(path: ".worktrees/fix-reattach", directoryHint: .isDirectory)
            await AskHarnessSample.keep([AskHarnessSample.editor(copy: copy)], project: root, client: hostClient)
        }
        guard let project = await store.open(root) else { return }
        await show(project)
    }

    /// The project open, in the state the harness shows.
    private func show(_ project: ProjectStore) async {
        await settle(1.0)
        project.viewState.isFilesPanelShown = true
        let files = provider.store(for: project)
        // The other states show a running server; `serveroff` shows the question,
        // even when an earlier run with the same support folder saved Start.
        if state == "serveroff" {
            await project.revokeLanguageServers()
        } else {
            project.allowLanguageServers()
        }
        let worktree = project.workspaces.first { $0.folderName == "fix-reattach" }?.path ?? project.main.path
        await settle(0.5)
        guard state != "notabs" else { return }
        if state.hasPrefix("gitlog") { project.viewState.toggleGitLog() }
        if state == "gitlog-nosidebar" { project.viewState.toggleSidebar() }
        files.open("daemon/conn.py", in: worktree)
        files.open("daemon/session.py", in: worktree)
        files.open("README.md", in: project.main.path)
        if let conn = files.tabs.first { files.activate(conn) }
        await settle(1.0)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { return }
        if let width = ProcessInfo.processInfo.environment["DRAKKAR_WINDOW_WIDTH"].flatMap(Double.init) {
            var frame = window.frame
            frame.size.width = width
            window.setFrame(frame, display: true)
        }
        window.makeKeyAndOrderFront(nil)
        if state == "serversettings" {
            coordinator.openWorkspaceSettings(for: project)
            return
        }
        if state == "editormenu" {
            await openEditorMenu(in: window)
            return
        }
        if state == "treemenu" {
            await settle(1.0)
            sidebar(in: window.contentView)?.showMenu(forRow: "daemon/")
            return
        }
        await apply(files: files, project: project, window: window)
    }

    private func apply(files: FilesStore, project: ProjectStore, window: NSWindow) async {
        switch state {
        case "changes":
            files.filter = .changes
        case "quick", "quickexcluded":
            files.setQuickOpenIncludesExcluded(state == "quickexcluded", in: files.active?.copy ?? files.copyPath)
            hooks.perform(.openFile(project))
            await settle(0.3)
            type("conn", in: window)
        case "find", "findempty":
            let none = "n  func zzqx no such thing in any file at all"
            files.search.query = TextQuery(state == "find" ? "reconnect" : none)
            hooks.perform(.findInFiles(project))
        case "findbar", "replace", "findclose":
            await openFindBar(replace: state == "replace", in: window)
        case "savefailed":
            await failSave(files: files)
        case "scrolled", "lsp", "endline", "link", "selection":
            await moveCaret(files: files, window: window)
        case "deleted":
            await deleteUnderEdits(files: files)
        case "conflict", "diff", "diff-chosen":
            await makeConflict(files: files)
            if state != "conflict" { await showDifference(in: window) }
        default:
            openDeepFile(files: files)
            await typeUnsaved(files: files)
            await showMarkdownOrMarkers(files: files, window: window)
            await showAsk(files: files, project: project)
        }
    }

    /// `ask`: lines 54–56 of conn.py selected beside the Ask panel, a follow-up typed in its field.
    private func showAsk(files: FilesStore, project: ProjectStore) async {
        guard state == "ask", let conn = files.active,
            let text = try? String(contentsOf: conn.copy.appending(path: conn.path), encoding: .utf8)
        else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 56 else { return }
        let length = lines[53...55].joined(separator: "\n").utf16.count
        await AskHarnessSample.showPanel(of: project, typing: nil)
        files.open(conn.path, in: conn.copy, at: .line(54, column: 0, length: length))
        await settle(0.5)
        await AskHarnessSample.showPanel(of: project, typing: AskHarnessSample.editorFollowUp)
    }

    private static let fileOpenedBesideConn = ["tree-deep": "daemon/proto/v1/frames.py", "picture": "assets/logo.png"]

    private func openDeepFile(files: FilesStore) {
        guard let path = Self.fileOpenedBesideConn[state], let conn = files.active else { return }
        files.open(path, in: conn.copy)
    }

    /// README.md in Split or Preview; for `markers`, the bar over conn.py with its conflict markers, and for
    /// `markers-merge` Merge… its button opens.
    private func showMarkdownOrMarkers(files: FilesStore, window: NSWindow) async {
        guard state.hasPrefix("markers"), let active = files.active else {
            showMarkdown(files: files)
            return
        }
        // The demo worktree is a rebase stopped on conn.py: its status is read before the bar shows.
        await files.refresh(active.copy)
        guard state == "markers-merge" else { return }
        await settle(0.4)
        views(of: ChromeButton.self, in: window.contentView)
            .first { !$0.isHiddenOrHasHiddenAncestor && $0.title == "Merge…" }?
            .onPress?()
    }

    /// README.md in Editor, Split or Preview for the `mdeditor`, `mdsplit` and `mdpreview` states.
    private func showMarkdown(files: FilesStore) {
        let modes: [String: MarkdownViewMode] = ["mdeditor": .editor, "mdsplit": .split, "mdpreview": .preview]
        guard let mode = modes[state], let readme = files.tabs.first(where: { $0.path == "README.md" }) else { return }
        files.activate(readme)
        files.setMarkdownMode(mode, for: readme)
    }

    /// Puts the caret inside a class (`scrolled`), or types where completion opens (`lsp`); for
    /// `link`, holds ⌘ over a call instead.
    private func moveCaret(files: FilesStore, window: NSWindow) async {
        if state == "selection" {
            await selectBackwards(in: window)
            return
        }
        if state == "endline" {
            await moveCaretToEnd(in: window)
            return
        }
        if state == "link" {
            await showDefinitionLink(in: window)
            return
        }
        guard let document = files.active else { return }
        guard state == "lsp" else {
            files.open(document.path, in: document.copy, at: .line(60, column: 8, length: 0))
            return
        }
        await settle(4)
        files.open(document.path, in: document.copy, at: .line(32, column: 28, length: 0))
        await settle(0.3)
        type("\n            self.reco", in: window)
    }

    /// Holds ⌘ over `reconnect` in `conn.reconnect()` once the language server is up, as the mouse would.
    private func showDefinitionLink(in window: NSWindow) async {
        await settle(4)
        guard let code = codeView(in: window.contentView) as? NSTextView else { return }
        let call = (code.string as NSString).range(of: "conn.reconnect()")
        guard call.location != NSNotFound else { return }
        code.reportCommandHover(at: call.location + 6)
    }

    /// Puts the caret on the empty last line after the final newline.
    private func moveCaretToEnd(in window: NSWindow) async {
        guard let code = codeView(in: window.contentView) as? NSTextView else { return }
        window.makeFirstResponder(code)
        let end = (code.string as NSString).length
        code.setSelectedRange(NSRange(location: end, length: 0))
        code.scrollRangeToVisible(NSRange(location: end, length: 0))
        await settle(0.4)
    }

    /// For `unsaved`, types into conn.py in front and session.py behind it with autosave off: the dots of unsaved
    /// edits on both tabs.
    private func typeUnsaved(files: FilesStore) async {
        guard state == "unsaved" else { return }
        var settings = store.settings
        settings.autosave = false
        await store.appSettings.save(settings)
        for document in files.tabs where document.path.hasPrefix("daemon/") {
            files.edited(document, text: document.buffer + "# mine\n")
        }
        await settle(0.5)
    }

    /// Types into the buffer, then deletes the file on disk, as an agent's `rm` would.
    private func deleteUnderEdits(files: FilesStore) async {
        guard let document = files.active else { return }
        files.edited(document, text: document.buffer + "# mine\n")
        try? FileManager.default.removeItem(at: document.url)
        await settle(1.5)
    }

    /// Types into the buffer, then lets "the agent" change the same file on disk: alone it changes `self.open()`,
    /// adds two lines and deletes a docstring; you alone add a timeout; both change `reconnect()`, and you
    /// delete the comment in `close` that the agent rewrites.
    private func makeConflict(files: FilesStore) async {
        guard let document = files.active else { return }
        let base = document.buffer
        let call = "            self.reconnect()\n"
        let comment = "        # sessions keep running on the host\n"
        let replay = "            self.attach(session_id)\n"
        let mine =
            base
            .replacingOccurrences(of: call, with: "            self.reconnect()  # mine\n")
            .replacingOccurrences(of: "id=session_id)\n", with: "id=session_id, timeout=5)\n")
            .replacingOccurrences(of: comment, with: "")
        files.edited(document, text: mine)
        let theirs =
            base
            .replacingOccurrences(of: call, with: "            self.reconnect(replay=True)\n")
            .replacingOccurrences(of: "        self.open()\n", with: "        self.open(retry=True)\n")
            .replacingOccurrences(
                of: replay,
                with: replay + "        if self.on_reconnect is not None:\n            self.on_reconnect(self)\n"
            )
            .replacingOccurrences(of: comment, with: "        # sessions keep running on the host until it restarts\n")
            .replacingOccurrences(of: "        \"\"\"Sessions attached through this connection.\"\"\"\n", with: "")
        try? Data(theirs.utf8).write(to: document.url)
        await settle(1.5)
    }

    /// Presses Show difference of the banner; for `diff-chosen`, then takes the agent's `reconnect` and your deletion
    /// of the comment in Merge…, as `»` `«` and `×` would.
    private func showDifference(in window: NSWindow) async {
        views(of: ChromeButton.self, in: window.contentView)
            .first { !$0.isHiddenOrHasHiddenAncestor && $0.title == "Show difference" }?
            .onPress?()
        guard state == "diff-chosen" else { return }
        // The first conflict is `reconnect`, the second the comment; the gutters are made anew after each press.
        for (label, right) in [("Accept into Result", true), ("Ignore", false), ("Accept into Result", false)] {
            await settle(0.4)
            pressGutterButton(label, right: right, in: window)
        }
        await settle(0.4)
        pressGutterButton("Ignore", right: true, in: window)
    }

    /// Presses the topmost button VoiceOver calls `label` in Merge…'s left or right gutter.
    private func pressGutterButton(_ label: String, right: Bool, in window: NSWindow) {
        guard let root = window.contentView else { return }
        let middle = root.convert(root.bounds, to: nil).midX
        let buttons = views(of: NSControl.self, in: root).filter { control in
            guard !control.isHiddenOrHasHiddenAncestor, control.accessibilityLabel() == label else { return false }
            return (control.convert(control.bounds, to: nil).midX > middle) == right
        }
        // Window coordinates grow upwards.
        let top = buttons.max { $0.convert($0.bounds, to: nil).midY < $1.convert($1.bounds, to: nil).midY }
        _ = top?.accessibilityPerformPress()
    }

    private func settle(_ seconds: Double = 0.6) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func type(_ text: String, in window: NSWindow) {
        (window.firstResponder as? NSTextView)?.insertText(
            text,
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
    }

    /// Opens the find bar as Edit › Find… or Edit › Replace… does, there being no button for it,
    /// and looks for `reconnect`; for `findclose`, closes it again with Esc.
    private func openFindBar(replace: Bool, in window: NSWindow) async {
        let action =
            replace ? #selector(EditorMenuCommands.replaceInFile(_:)) : #selector(EditorMenuCommands.findInFile(_:))
        guard let code = codeView(in: window.contentView) else { return }
        window.makeFirstResponder(code)
        // Find first: with Replace the first command would focus the Replace with field.
        NSApp.sendAction(#selector(EditorMenuCommands.findInFile(_:)), to: code, from: nil)
        await settle(0.2)
        type("reconnect", in: window)
        await settle(0.2)
        // Again from the code: the find bar keeps the typed query and shows its matches.
        window.makeFirstResponder(code)
        NSApp.sendAction(action, to: code, from: nil)
        guard state == "findclose" else { return }
        // Esc in the find field, as the key would.
        await settle(0.4)
        window.firstResponder?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    /// Selects back from the end of `self.reconnect` with ⌥⇧← twice, as the keys would: the caret
    /// stays at the start of the selection.
    private func selectBackwards(in window: NSWindow) async {
        guard let code = editorText(in: window.contentView) else { return }
        let call = (code.string as NSString).range(of: "self.reconnect()")
        guard call.location != NSNotFound else { return }
        window.makeFirstResponder(code)
        code.setSelectedRange(NSRange(location: call.location + 14, length: 0))
        code.scrollRangeToVisible(call)
        await settle(0.3)
        for _ in 0..<2 { code.doCommand(by: #selector(NSResponder.moveWordLeftAndModifySelection(_:))) }
    }

    /// Selects a word on line 4 and opens the editor's menu as VoiceOver's Show menu does, there
    /// being no click to make.
    private func openEditorMenu(in window: NSWindow) async {
        await settle(3)
        guard let code = codeView(in: window.contentView) as? NSTextView else { return }
        window.makeFirstResponder(code)
        let text = code.string as NSString
        var start = 0
        for _ in 0..<3 { start = NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0))) }
        let letter = text.rangeOfCharacter(from: .letters, range: NSRange(location: start, length: text.length - start))
        code.setSelectedRange(NSRange(location: letter.location == NSNotFound ? start : letter.location, length: 0))
        code.selectWord(nil)
        _ = code.accessibilityPerformShowMenu()
    }

    /// Types into the buffer and saves into a folder that refuses writing, as a full disk or a
    /// lost permission would; the folder opens again once the save failed.
    private func failSave(files: FilesStore) async {
        guard let document = files.active else { return }
        let folder = document.url.deletingLastPathComponent().path(percentEncoded: false)
        let manager = FileManager.default
        let mode = (try? manager.attributesOfItem(atPath: folder)[.posixPermissions] as? Int) ?? 0o755
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        files.edited(document, text: document.buffer.replacingOccurrences(of: "self.reconnect()", with: "self.retry()"))
        await files.save(document)
        try? manager.setAttributes([.posixPermissions: mode], ofItemAtPath: folder)
    }

    /// The Files tree.
    private func sidebar(in view: NSView?) -> FilesSidebarView? {
        guard let view else { return nil }
        if let sidebar = view as? FilesSidebarView { return sidebar }
        return view.subviews.lazy.compactMap { self.sidebar(in: $0) }.first
    }

    /// The visible editor's text view.
    private func editorText(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView, view is any EditorMenuCommands, !view.isHiddenOrHasHiddenAncestor {
            return text
        }
        return view.subviews.lazy.compactMap { self.editorText(in: $0) }.first
    }

    /// The visible code view: the text view that takes the editor's menu commands.
    private func codeView(in view: NSView?) -> NSView? {
        guard let view else { return nil }
        if view is any EditorMenuCommands, !view.isHiddenOrHasHiddenAncestor { return view }
        for child in view.subviews {
            if let found = codeView(in: child) { return found }
        }
        return nil
    }
}
#endif
