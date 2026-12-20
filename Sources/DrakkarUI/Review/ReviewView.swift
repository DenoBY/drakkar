import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// What the Review mode asks of the rest of the window.
@MainActor
struct ReviewActions {
    /// Shows Merge and Push choices above the split button.
    var showEndMenu: (ReviewStore, WorkspaceModel, NSView) -> Void
    /// Opens a file of the reviewed copy in an editor tab, at a one-based line when given.
    var openFile: (URL, Int?) -> Void
    /// Opens the Git log (⌘9) on a branch.
    var showLog: (String?) -> Void
    /// What lives on which machine, and which of them do not answer; `nil` without servers.
    var machines: () -> MachineMarks? = { nil }
    /// The project's files, whose language servers the diff's ⌘-hover link and Go to definition ask; made
    /// the first time they are asked for.
    var files: () -> FilesStore? = { nil }
}

/// The work area of the Review mode: header, the diff with notes, and the footer actions.
///
/// CHANGED FILES lives in the sidebar; this view fills it and takes the keyboard from it.
final class ReviewView: FlippedView {
    let store: ReviewStore
    private weak var project: ProjectStore?
    let actions: ReviewActions
    private let header = ReviewHeader()
    private let fileList: ReviewFileList
    let diffView = DiffView(
        options: DiffView.Options(lines: .review, noteInset: ReviewMetrics.diffNoteInset, namesUnreadable: true)
    )
    /// Over the diff while it shows a changed image or PDF: its versions as pictures.
    private let pictures = ReviewPictureCompare()
    /// ⌘F: the find bar over the diff.
    private lazy var find = ReviewFind(diff: diffView)
    private let footer = ReviewFooter()
    /// Over the files while a merge or rebase of the target stopped halfway in the workspace: Abort, Resolve….
    private let operationBar = OperationBar(.resolve)
    /// Abort of `operationBar`: the question first when it loses something.
    private let askFirst = AskFirst()
    /// Over the diff of an agent file that was not carried.
    private let agentConflictBar = AgentFileConflictBar()
    /// Over the diff while the project has not said whether its language servers may start: Start, Not now.
    let permissionBar = ServerPermissionBar()
    /// Over the diff while the place's server does not answer: the last known changes, Reconnect.
    private let offlineStrip = OfflineStrip()
    /// The place's server while it does not answer.
    var offline: OfflineMachine?
    private var liftsNotices = false
    private var empty: EmptyStateView?
    /// `fix-reattach has no changes against main.`, centred where the diff would be.
    private let emptyLine = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    /// Title and message of `empty`.
    private var emptyWords: [String]?
    private var loop: ObservationLoop?
    var shownSelection: ReviewSelection?
    var notes: [DiffLineID: LineNote] = [:]
    var noteViews: [DiffLineID: NSView] = [:]
    var editing: Editing?
    /// The file clicked in CHANGED FILES: its draft takes the keyboard when it opens again.
    var draftKeyboardPath: String?
    /// The project's files, whose language servers the ⌘-hover link asks.
    weak var files: FilesStore?
    /// The file shown, as Review holds it on its language server.
    var heldFile: ReviewedFile?
    /// The line of a definition in a changed file picked for it: the cursor goes there once the file shows.
    var pendingDefinition: (path: String, line: DiffLineID)?

    /// The note being written in the file at `path` and where it is: its line, its saved note, the text
    /// of the row clicked and the picked rows of a new note on a range.
    struct Editing {
        var path: String
        var place: NoteDraft.Place

        var line: DiffLineID { place.lineID }
    }
    private var openMode: ReviewOpenModeFollow
    private var reloadSignature: [Int] = []
    /// True when the copy changed while Review was hidden.
    private var isStale = false

    /// Creates the work area; `fileList` is CHANGED FILES in the sidebar, which it fills and leads.
    init(store: ReviewStore, project: ProjectStore, fileList: ReviewFileList, actions: ReviewActions) {
        self.store = store
        self.project = project
        self.fileList = fileList
        self.actions = actions
        openMode = ReviewOpenModeFollow(project.windowApp?.settings.reviewOpenMode ?? .diff)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        diffView.delegate = self
        diffView.definitions = self
        askFirst.delegate = self
        diffView.mode = openMode.openingMode
        pictures.mode = diffView.mode
        pictures.keymap = { [weak self] in self?.keymap ?? [:] }
        diffView.keymap = { [weak self] in self?.keymap ?? [:] }
        emptyLine.alignment = .center
        emptyLine.isHidden = true
        offlineStrip.isHidden = true
        permissionBar.isHidden = true
        permissionBar.onStart = { [weak project] in project?.allowLanguageServers() }
        permissionBar.onNotNow = { [weak project] in project?.postponeLanguageServers() }
        [header, offlineStrip, operationBar, agentConflictBar, permissionBar, find.bar, diffView, pictures, emptyLine]
            .forEach(addSubview)
        addSubview(footer)
        find.bar.isHidden = true
        find.onShowChange = { [weak self] in self?.needsLayout = true }
        wireAgentFiles()
        wireOperationBar()
        fileList.onSelect = { [weak self] path in
            guard let self else { return }
            // Picking the file shown again keeps the note being written.
            let isOtherFile = path != shownSelection?.file.path
            if isOtherFile { closeEditor() }
            draftKeyboardPath = isOtherFile && fileList.selectedByClick ? path : nil
            store.select(path)
        }
        fileList.onEnterDiff = { [weak self] in
            guard let self, !diffView.isHidden else { return }
            if pictures.isHidden { diffView.takeKeyboard() } else { pictures.takeKeyboard() }
        }
        fileList.onOtherKey = { [weak self] event in
            self?.handleKey(event) ?? false
        }
        fileList.menuEntries = { [weak self] scope in
            guard let self else { return [] }
            return ReviewTreeMenu.entries(
                scope,
                store: store,
                links: treeMenuLinks,
                keymap: keymap,
                rollbackRefusal: offline?.refusal
            )
        }
        fileList.keymap = { [weak self] in self?.keymap ?? [:] }
        fileList.onTreeCommand = { [weak self, weak store] command, scope in
            guard let store else { return }
            ReviewTreeMenu.perform(command, scope, store: store, window: self?.window)
        }
        fileList.onRollback = { [weak self, weak store] scope in
            // The rollback runs on the place's server: nothing goes back while it does not answer.
            guard let store, self?.offline == nil else { return }
            Task { await store.beginRollback(scope) }
        }
        fileList.onUnversionedFold = { [weak store] group, isOpen in store?.setUnversionedOpen(isOpen, group: group) }
        fileList.onAgentFilesFold = { [weak store] isOpen in store?.setAgentFilesOpen(isOpen) }
        header.modes.onChange = { [weak self] index in
            guard let self else { return }
            self.diffView.mode = Self.modes[index]
            self.pictures.mode = self.diffView.mode
            self.updateNoteInsets()
            self.keepKeyboardOffHiddenEditor()
        }
        header.status.onPress = { [weak store] in store?.openAgentTab() }
        header.compare.onUncommitted = { [weak store] in store?.compare(.uncommitted) }
        header.compare.onBase = { [weak self] anchor in self?.pressBase(anchor) }
        header.compare.onCloseCommit = { [weak store] in store?.closeCommit() }
        header.picker.onPress = { [weak self] anchor in self?.showProjectMenu(from: anchor) }
        fileList.onProjectBase = { [weak self] prefix, anchor in
            Task { await self?.showBaseMenu(from: anchor, project: prefix) }
        }
        header.commits.onPress = { [weak self] in
            guard let self else { return }
            self.actions.showLog(self.store.target?.branch)
        }
        wireFooter()
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static let modes: [DiffMode] = [.wholeFile, .changes, .final]

    /// Carry synced files in SYNCED FILES and Update project in the strip over a file not carried.
    private func wireAgentFiles() {
        agentConflictBar.isHidden = true
        agentConflictBar.onUpdate = { [weak store] in
            guard let store else { return }
            Task { await store.bringBaseIntoAgentFile() }
        }
        fileList.onCarryAgentFiles = { [weak store] in
            guard let store else { return }
            Task { await store.carryAgentFiles() }
        }
    }

    /// Resolve… opens Conflicts again on the stop; Abort asks first when it loses something, as in Conflicts.
    private func wireOperationBar() {
        operationBar.isHidden = true
        operationBar.onContinue = { [weak self] in
            guard let self, let target = store.target else { return }
            if store.stoppedInTargetProject != nil {
                Task { await self.store.openTargetProjectConflicts() }
                return
            }
            Task { await self.store.conflicts.openConflicts(of: target) }
        }
        operationBar.onAbort = { [weak self] in
            guard let self else { return }
            let store = store
            if let stopped = store.stoppedInTargetProject {
                askFirst.abort(
                    shown: stopped.operation,
                    question: { await store.targetProjectAbortQuestion() },
                    abort: { await store.abortTargetProject(operation: $0) }
                )
                return
            }
            guard let target = store.target, let shown = target.stoppedOperation else { return }
            // Abort undoes only the stop the user saw: the bar's, or the one the question names.
            askFirst.abort(
                shown: shown,
                question: { await store.conflicts.stoppedAbortQuestion(of: target) },
                abort: { await store.conflicts.abortStopped(target, operation: $0) }
            )
        }
    }

    // MARK: - Render

    func render() {
        guard let project, let target = store.target else { return }
        let files = store.files
        let notes = store.notebook.notes
        let selection = store.selection
        // As Settings promises, a new Open files as applies to the file shown at once.
        if let mode = openMode.take(project.windowApp?.settings.reviewOpenMode ?? .diff) {
            diffView.switchMode(to: mode)
        }
        showOffline(actions.machines()?.offline(place: project.project.root.path))
        header.show(store: store, project: project, target: target, offline: offline)
        find.bar.keymap = keymap
        diffView.askKeys = Keymap.keys(ofCommand: "ask", in: keymap)
        header.modes.selectedIndex = Self.modes.firstIndex(of: diffView.mode) ?? 1
        header.modes.isHidden = selection == nil
        // First, as a draft opened again or moved by a write changes the drafts read below in this pass.
        if selection != shownSelection { show(selection) }
        var counts: [String: Int] = [:]
        for note in notes { counts[note.note.path, default: 0] += 1 }
        let drafts = store.notebook.drafts
        let draftHints = drafts.mapValues { "Unsaved note on " + Self.caption(of: $0) }
        let agentFiles = store.agentFiles
        fileList.showAgentFiles(
            agentFiles.files,
            conflicts: Set(agentFiles.conflicts.keys),
            unreadable: agentFiles.unreadable,
            failed: agentFiles.failure != nil,
            selected: selection?.file.path,
            notes: counts,
            drafts: draftHints,
            isOpen: store.isAgentFilesOpen
        )
        if store.shownCommit != nil {
            // A commit is read-only: what stopped in the copy is the copy's view's.
            showOperation(nil)
        } else if let stopped = store.stoppedInTargetProject {
            showOperation(stopped.operation, project: stopped.name)
        } else {
            showOperation(store.canMerge(target) ? target.stoppedOperation : nil)
        }
        showAgentConflict(store.selectedAgentConflict, base: agentFiles.baseName, copy: store.name(of: target))
        if self.files == nil { self.files = actions.files() }
        showPermissionQuestion(project)
        fileList.show(
            files,
            projects: store.treeProjects,
            tracked: store.groups.tracked.count,
            selected: selection?.file.path,
            notes: counts,
            drafts: draftHints,
            openUnversioned: store.openUnversioned,
            isLoading: store.isLoading
        )
        // Notes on a commit go now or stay: they never wait for the server.
        let waitsFor = store.shownCommit == nil ? offline?.name : nil
        footer.show(store: store, target: target, notes: notes, drafts: drafts.count, offline: waitsFor)
        footer.isHidden = !store.showsFooter
        diffView.rollsBackBlocks = store.rollsBackBlocks
        diffView.rollbackRefusal = offline?.refusal ?? store.blockRollbackRefusal
        showNotes(notes.filter { $0.note.path == selection?.file.path })
        updateEmptyState(target: target, isEmpty: store.groups.tracked.isEmpty && selection == nil && !store.isLoading)
        reloadWhenChanged(project, target)
        needsLayout = true
    }

    /// The strip over the diff while the place's server does not answer.
    private func showOffline(_ machine: OfflineMachine?) {
        let changed = offline != machine
        offline = machine
        if let machine {
            offlineStrip.show(
                lead: machine.lead,
                rest: "The last known changes. Notes can be written; they go to the agent when \(machine.name) is "
                    + "back. Merge and Push wait for the connection."
            )
        }
        offlineStrip.isHidden = machine == nil
        if changed { needsLayout = true }
    }

    /// Reconnect of the strip and of Merge's notice.
    private func reconnect() {
        guard let offline else { return }
        actions.machines()?.machines.perform(.reconnect(offline.name))
    }

    /// The yellow bar over the files while a merge or rebase waits in the workspace.
    private func showOperation(_ operation: GitOperation?, project: String? = nil) {
        if let operation { operationBar.show(operation, isBusy: store.isRunning, project: project) }
        guard operationBar.isHidden != (operation == nil) else { return }
        operationBar.isHidden = operation == nil
        needsLayout = true
    }

    /// The yellow strip over the diff while it shows an agent file that was not carried.
    private func showAgentConflict(_ conflict: AgentFileConflict?, base: String, copy: String) {
        if let conflict { agentConflictBar.show(conflict, base: base, copy: copy) }
        guard agentConflictBar.isHidden != (conflict == nil) else { return }
        agentConflictBar.isHidden = conflict == nil
        needsLayout = true
    }

    /// Puts another file, or the same file read again, in the diff.
    private func show(_ selection: ReviewSelection?) {
        // The same file read again (an agent's write, a rollback, Add to git) keeps its notes and the
        // note being written: the diff keeps the views below its lines.
        // The same path in a commit and in the copy's changes is two files.
        let isSameFile =
            shownSelection != nil && selection?.file.path == shownSelection?.file.path
            && selection?.commit == shownSelection?.commit
        let previousPath = shownSelection?.file.path
        shownSelection = selection
        if !isSameFile {
            editing = nil
            noteViews = [:]
            notes = [:]
        }
        diffView.revision = selection?.commit.map(GitText.short)
        diffView.document = selection.map { DiffDocument(diff: $0.diff, newFileLines: $0.newFileLines) }
        pictures.show(selection?.pictures, path: selection?.file.path)
        if isSameFile {
            // More lines may widen the number column the kept notes line up with.
            updateNoteInsets()
            followEditedLine()
        } else if let path = selection?.file.path {
            reopenDraft(inFile: path)
        }
        holdShownFile()
        if let pending = pendingDefinition, let selection {
            if selection.file.path == pending.path {
                pendingDefinition = nil
                if selection.commit == nil { revealDefinition(pending.line) }
            } else if selection.file.path != previousPath {
                pendingDefinition = nil
            }
        }
    }

    /// Reads the changes again after git saw the copy change (the same refresh the sidebar counts come from).
    ///
    /// A hidden Review only notes it: the changes are read when it shows again.
    private func reloadWhenChanged(_ project: ProjectStore, _ target: WorkspaceModel) {
        var signature = [
            target.gitRevision, target.additions, target.deletions,
            target.isMain ? project.gitState.uncommittedCount : target.uncommittedCount ?? -1, target.isMerged ? 1 : 0,
            // A carry or a check of the agent files changes what SYNCED FILES lists.
            target.syncsAgentFiles ? 1 : 0, target.agentFileConflicts.count,
        ]
        // The projects of a folder of several change in their own stores.
        signature += store.projectsSignature
        if reloadSignature.isEmpty {
            reloadSignature = signature
        } else if signature != reloadSignature {
            reloadSignature = signature
            if isShownInWindow { store.reload() } else { isStale = true }
        }
    }

    var isShownInWindow: Bool {
        window != nil && !isHiddenOrHasHiddenAncestor
    }

    /// Reads the changes that came while Review was hidden.
    private func reloadIfStale() {
        guard isStale, isShownInWindow else { return }
        isStale = false
        store.reload()
    }

    /// A failed read explains itself; no changes (untracked files aside, until one is picked) is one centred
    /// line saying against what.
    private func updateEmptyState(target: WorkspaceModel, isEmpty: Bool) {
        let name = store.name(of: target)
        // A project picked in the header has no changes of its own: it is the one named.
        let shownProject = store.shownProject
        let shown = store.targetProjects.first { $0.prefix == shownProject }?.name ?? name
        let base = store.compareBase ?? (store.showsProjects ? "its bases" : store.mainBranch)
        // Each project of a workspace of several went into its own branch: `main and develop`.
        var branches: [String] = []
        for slice in store.projects where !branches.contains(slice.mergeBranch) { branches.append(slice.mergeBranch) }
        let into =
            store.isGroup(target) && !branches.isEmpty
            ? branches.joined(separator: " and ") : store.mergeTarget(of: target).name
        let reason =
            if let commit = store.shownCommit {
                "\(GitText.short(commit.hash)) changes no files."
            } else if target.isMerged && !target.isMain {
                "Everything in \(name) is in \(into) now."
            } else if store.comparison == .sinceBase {
                "\(shown) has no changes against \(base)."
            } else {
                "\(shown) has no uncommitted changes."
            }
        emptyLine.stringValue = reason
        emptyLine.isHidden = !isEmpty || store.loadError != nil
        guard let error = store.loadError else {
            empty?.removeFromSuperview()
            empty = nil
            emptyWords = nil
            return
        }
        let title = "Changes not read"
        // Rebuilt only when the words change: every render would otherwise replace it.
        if empty != nil, emptyWords == [title, error] { return }
        empty?.removeFromSuperview()
        let view = EmptyStateView(title: title, message: error)
        addSubview(view, positioned: .below, relativeTo: footer)
        empty = view
        emptyWords = [title, error]
    }

    /// Keeps the notices above the footer while it is shown under them: with the Git log open the footer
    /// sits above the log, and the notices stay in the corner as in every other mode.
    private func liftNotices() {
        guard let window, let host = OverlayHost.of(window) else { return }
        let footerUnderNotices = convert(bounds, to: nil).minY <= host.noticeBase
        if !footer.isHidden && !isHiddenOrHasHiddenAncestor && footerUnderNotices {
            host.noticeLift = ReviewMetrics.footerHeight
            liftsNotices = true
        } else if liftsNotices {
            host.noticeLift = 0
            liftsNotices = false
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        liftNotices()
        releaseHeldFile()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        liftNotices()
        reloadIfStale()
        holdShownFile()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        // A closed project takes the view out of the window: the lift must not outlive the footer.
        if newWindow !== window, liftsNotices, let window, let host = OverlayHost.of(window) {
            host.noticeLift = 0
            liftsNotices = false
        }
        if newWindow == nil { releaseHeldFile() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reloadIfStale()
        holdShownFile()
    }

    override func layout() {
        super.layout()
        liftNotices()
        let headerHeight = ReviewMetrics.headerHeight
        let footerHeight = footer.isHidden ? 0 : ReviewMetrics.footerHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        footer.frame = NSRect(x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight)
        let stripHeight = offlineStrip.isHidden ? 0 : offlineStrip.height(forWidth: bounds.width)
        offlineStrip.frame = NSRect(x: 0, y: headerHeight, width: bounds.width, height: stripHeight)
        let operationTop = headerHeight + stripHeight
        let operationHeight = operationBar.isHidden ? 0 : operationBar.height(forWidth: bounds.width)
        operationBar.frame = NSRect(x: 0, y: operationTop, width: bounds.width, height: operationHeight)
        let barTop = operationTop + operationHeight
        let barHeight = agentConflictBar.isHidden ? 0 : ReviewMetrics.agentConflictBarHeight
        agentConflictBar.frame = NSRect(x: 0, y: barTop, width: bounds.width, height: barHeight)
        let permissionTop = barTop + barHeight
        let permissionHeight = permissionBar.isHidden ? 0 : FilesMetrics.bannerHeight
        permissionBar.frame = NSRect(x: 0, y: permissionTop, width: bounds.width, height: permissionHeight)
        let hasFile = shownSelection != nil && empty == nil && emptyLine.isHidden
        // Find searches text: over pictures it waits, open, for the next file with text.
        let showsFind = find.isOpen && hasFile && !pictures.showsPictures
        let findTop = permissionTop + permissionHeight
        let findHeight = showsFind ? find.bar.height : 0
        find.bar.frame = NSRect(x: 0, y: findTop, width: bounds.width, height: findHeight)
        find.bar.isHidden = !showsFind
        let bodyTop = findTop + findHeight
        let bodyHeight = max(0, bounds.height - bodyTop - footerHeight)
        let diffX: CGFloat = 0
        let diffWidth = bounds.width
        // No file header row: CHANGED FILES already names the file, its status and counts.
        diffView.frame = NSRect(x: diffX, y: bodyTop, width: diffWidth, height: bodyHeight)
        diffView.isHidden = !hasFile
        // The diff stays under the pictures: its keys work from them, and it says why when nothing was read.
        pictures.frame = diffView.frame
        pictures.isHidden = !hasFile || !pictures.showsPictures
        empty?.frame = NSRect(x: diffX, y: bodyTop, width: diffWidth, height: bodyHeight)
        place(emptyLine, x: diffX, top: bodyTop, height: bodyHeight, width: diffWidth)
        resizeNotes()
    }

    var askFile: (code: AskCode, copy: URL)? {
        guard let target = store.target, let file = shownSelection?.file, shownSelection?.commit == nil,
            file.kind != .deleted
        else { return nil }
        return (AskCode(path: file.path), target.path)
    }

    /// Gives the diff the keyboard.
    func focusDiff() {
        diffView.takeKeyboard()
    }

    // MARK: - Actions

    private func wireFooter() {
        footer.send.main.onPress = { [weak store] in store?.notebook.sendNotes() }
        footer.send.more.onPress = { [weak self] in self?.showSendMenu() }
        offlineStrip.onReconnect = { [weak self] in self?.reconnect() }
        // Merge looks off while the server does not answer; a click says why, once.
        footer.split.main.onPressWhileOff = { [weak self] in
            guard let self, let offline = self.offline else { return }
            self.store.refuseMergeOffline(on: offline.name)
        }
        footer.copy.onPress = { [weak self] in self?.copyNotes(from: self?.footer.copy) }
        footer.copyMain.onPress = { [weak self] in self?.copyNotes(from: self?.footer.copyMain) }
        footer.clear.onPress = { [weak store] in store?.notebook.clearNotes() }
        footer.delete.onPress = { [weak self] in self?.beginDelete() }
        footer.openTerminal.onPress = { [weak self] in
            guard let self, let target = self.store.target else { return }
            self.project?.openShell(in: target)
        }
        footer.deleteMerged.onPress = { [weak self] in self?.beginDelete() }
        footer.more.onPress = { [weak self] in self?.showNoteMenu() }
        footer.split.main.onPress = { [weak store] in
            guard let store, let target = store.target else { return }
            Task { await store.finish.beginMerge(target) }
        }
        footer.split.more.onPress = { [weak self] in
            guard let self, let target = self.store.target else { return }
            self.actions.showEndMenu(self.store, target, self.footer.split)
        }
        footer.resolveMine.onPress = { [weak store] in
            guard let store, let target = store.target else { return }
            store.showGroupConflict(of: target)
            Task { await store.conflicts.resolveMyself() }
        }
        footer.askAgent.onPress = { [weak store] in
            guard let store, let target = store.target else { return }
            store.showGroupConflict(of: target)
            Task { await store.askAgentToResolve() }
        }
    }

    /// The "vs" side of the header: it switches to "vs", or, already there, opens the base list; the projects
    /// of several shown together pick their bases on their own rows instead.
    private func pressBase(_ anchor: NSView) {
        if store.comparison != .sinceBase {
            store.compare(.sinceBase)
        } else if store.compareLabel?.opensBaseList == true {
            Task { await showBaseMenu(from: anchor) }
        }
    }

    /// The list of projects under the header's picker: All projects, then each project with the lines it adds and
    /// removes in the comparison shown, ✓ at the one shown.
    private func showProjectMenu(from anchor: NSView) {
        guard let window = anchor.window else { return }
        let shown = store.shownProject
        let font = DesignTokens.Text.monoSmall.nsFont
        func item(_ title: String, prefix: String?, additions: Int, deletions: Int, icon: Bool) -> MenuEntry {
            var item = MenuItem(title, icon: icon ? .folder : nil) { [weak store] in store?.pickProject(prefix) }
            if !icon { item.makeLeading = { NSView() } }
            item.tick = shown == prefix
            item.isCurrent = shown == prefix
            let counts = ReviewTargetLook.counts(additions, deletions, font: font)
            item.note = counts.string
            item.noteRuns = counts
            return .item(item)
        }
        let choices = store.projectChoices
        let all = store.targetGroups
        var entries = [
            item("All projects", prefix: nil, additions: all.additions, deletions: all.deletions, icon: false),
            .divider,
        ]
        entries += choices.map {
            item($0.name, prefix: $0.prefix, additions: $0.additions, deletions: $0.deletions, icon: true)
        }
        header.picker.isOpen = true
        let menu = PopupMenu(entries, width: ReviewMetrics.projectMenuWidth)
        let below = anchor.convert(anchor.bounds, to: nil)
        menu.show(in: window, anchor: below, placement: .belowLeading) { [weak self] in
            self?.header.picker.isOpen = false
        }
    }

    /// The base list under "vs": the found base with where it comes from, then the other branches.
    ///
    /// - Parameters:
    ///   - anchor: The view the list opens under.
    ///   - prefix: The project of a copy of several whose row's `vs <base> ▾` opened it; `nil` for the header's.
    private func showBaseMenu(from anchor: NSView, project prefix: String? = nil) async {
        let target = store.target
        let choices: [BaseBranch]
        if let prefix {
            choices = await store.baseChoices(inProject: prefix)
        } else {
            choices = await store.baseChoices()
        }
        let slice = prefix.flatMap(store.slice(of:))
        // Re-check after await: the review may have moved to another copy or left "vs"; a project's row
        // picks its base from either side.
        guard let window = anchor.window, store.target === target, prefix != nil || store.comparison == .sinceBase,
            let current = prefix == nil ? store.compareBase : slice?.compareBase
        else { return }
        func item(_ name: String, note: String?) -> MenuEntry {
            var item = MenuItem(name, icon: .branch) { [weak store] in
                if let prefix { store?.pickBase(name, inProject: prefix) } else { store?.pickBase(name) }
            }
            item.iconColor = Theme.Color.statusRemote
            item.monoTitle = true
            item.note = note
            item.noteColor = name == current ? Theme.Color.textBody : Theme.Color.textMuted
            item.tick = name == current
            item.indent = DesignTokens.Space.s8
            return .item(item)
        }
        var entries: [MenuEntry] = []
        if let found = prefix == nil ? store.foundBase : slice?.foundBase {
            entries += [.header("FOUND"), item(found.name, note: found.note)]
        }
        if !choices.isEmpty {
            entries.append(.header("BRANCHES"))
            entries += choices.map { item($0.name, note: nil) }
        }
        let menu = PopupMenu(
            entries,
            width: ReviewMetrics.compareMenuWidth,
            searchPlaceholder: "Search branches",
            footnote: "A picked base stays for this branch until the project is closed."
        )
        menu.show(in: window, anchor: anchor.convert(anchor.bounds, to: nil), placement: .belowLeading)
    }

    /// The running agents of the target above Send's `⌄`, ✓ at the one Send names: a pick sends the notes to it.
    private func showSendMenu() {
        guard let window else { return }
        let chosen = store.targetAgent
        // A server that does not answer tells no live status: every dot is grey.
        let answers = offline == nil
        let items = store.sendAgents.map { agent in
            let pane = agent.pane
            var item = MenuItem(agent.label, glyph: pane.kind.mark) { [weak store, weak pane] in
                guard let pane else { return }
                store?.notebook.sendNotes(to: pane)
            }
            item.iconColor = pane.kind.markColor
            item.tick = pane === chosen
            let status = pane.displayStatus
            item.status = answers ? (status.isCalm ? nil : status.wordParts.word, status.dotStyle) : (nil, .quiet)
            return item
        }
        let width = PopupMenu.width(fitting: items, in: ReviewMetrics.sendMenuWidth...ReviewMetrics.sendMenuMaxWidth)
        let menu = PopupMenu([.header("SEND TO")] + items.map(MenuEntry.item), width: width)
        let send = footer.send
        send.more.isOn = true
        menu.show(in: window, anchor: send.convert(send.bounds, to: nil), placement: .aboveTrailing) { [weak send] in
            send?.more.isOn = false
        }
    }

    /// Copy and Clear of the notes, above the ⋯ that stands in for them in a narrow footer.
    private func showNoteMenu() {
        guard let window else { return }
        let anchor = footer.more
        let entries: [MenuEntry] = [
            .item(MenuItem(footer.noteCopy.title, icon: .copy) { [weak self] in self?.copyNotes(from: nil) }),
            .item(MenuItem(footer.clear.title, icon: .close) { [weak store] in store?.notebook.clearNotes() }),
        ]
        let menu = PopupMenu(entries, width: ReviewMetrics.noteMenuWidth)
        let rect = anchor.convert(anchor.bounds, to: nil)
        let height = ReviewMetrics.menuPadding * 2 + Metrics.menuRowHeight * 2
        let top = NSPoint(x: rect.minX, y: rect.maxY + ReviewMetrics.noteMenuGap + height)
        anchor.isOn = true
        menu.show(in: window, anchor: nil, placement: .at(top)) { [weak anchor] in anchor?.isOn = false }
    }

    private func beginDelete() {
        guard let target = store.target else { return }
        Task { await store.finish.beginDelete(target) }
    }

    private func copyNotes(from button: ChromeButton?) {
        guard let markdown = store.notebook.notesMarkdown else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        if let button { footer.flashCopied(button) }
    }

    private var keymap: [String: String] {
        project?.windowApp?.settings.keymap ?? [:]
    }

    private var treeMenuLinks: ReviewTreeMenu.Links {
        ReviewTreeMenu.Links(
            openFile: { [weak self] url in self?.actions.openFile(url, nil) },
            window: { [weak self] in self?.window },
            askAbout: { [weak self] path in
                guard let self, let project, let target = store.target else { return }
                project.shownStore.askInPanel(about: AskCode(path: path), in: target.path)
            }
        )
    }

    private func openSelectedFile() {
        guard let target = store.target, let file = shownSelection?.file, file.kind != .deleted else { return }
        actions.openFile(target.path.appending(path: file.path), nil)
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    /// `i` opens the file; the diff's own keys, ⌘F and ⌘G work from CHANGED FILES too.
    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if modifiers.isEmpty, event.shortcutCharacters == "i" {
            openSelectedFile()
            return true
        }
        // Outside the diff Edit › Find… has no target: its key comes here as a plain press.
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.shortcutCharacters?.lowercased(), flags) {
        case ("f", .command):
            findInFile(nil)
            return true
        case ("g", .command), ("g", [.command, .shift]):
            return self.diffView(diffView, findNextBackwards: flags.contains(.shift))
        default:
            return diffView.performCommandKey(event)
        }
    }
}

extension ReviewView: DiffViewDelegate {
    func diffView(_ diffView: DiffView, didClickLineNumberOf line: DiffRowLine) {
        beginEditing(line.id, note: notes[line.id], rowText: line.text)
    }

    func diffView(_ diffView: DiffView, didAskNoteOn pick: DiffPick) {
        guard let last = pick.rows.last else { return }
        // One note per row: a range ending on a noted row edits that note.
        if let existing = notes[last.id] {
            beginEditing(last.id, note: existing, rowText: last.text)
        } else {
            let range = NoteRange(excerpt: pick.excerpt, block: pick.block)
            beginEditing(last.id, note: nil, rowText: last.text, range: range)
        }
    }

    func diffView(_ diffView: DiffView, openInEditorAt line: Int) {
        guard let target = store.target, let file = shownSelection?.file, file.kind != .deleted else { return }
        // A commit's line is not the working copy's: the file opens as it is now.
        actions.openFile(target.path.appending(path: file.path), shownSelection?.commit == nil ? line : nil)
    }

    func diffView(_ diffView: DiffView, stepFileBy offset: Int) {
        guard let current = shownSelection?.file.path, let path = store.file(offset, from: current) else { return }
        closeEditor()
        store.select(path)
    }

    func diffViewWantsToLeave(_ diffView: DiffView) -> Bool {
        // The sidebar may be hidden (⌘B): the keyboard then stays in the diff.
        guard !fileList.isHiddenOrHasHiddenAncestor else { return false }
        return fileList.takeKeyboard()
    }

    func diffView(_ diffView: DiffView, rollBack blocks: [ChangeBlock]) {
        Task { await store.rollBack(blocks) }
    }

    func diffViewDidReloadRows(_ diffView: DiffView) {
        find.rowsChanged()
    }

    func diffView(_ diffView: DiffView, findNextBackwards backwards: Bool) -> Bool {
        // Over pictures the bar waits hidden: its keys are the pictures' then.
        guard find.isOpen, !find.bar.isHidden else { return false }
        find.step(backwards: backwards)
        return true
    }

    func diffViewCancelled(_ diffView: DiffView) -> Bool {
        guard find.isOpen, !find.bar.isHidden else { return false }
        find.close()
        return true
    }

    func diffViewDidChangeSelection(_ diffView: DiffView) {
        guard let project, let target = store.target else { return }
        let showsCopyLines = shownSelection?.commit == nil
        let code = showsCopyLines ? diffView.selectedCode : nil
        project.shownStore.askSelected(code, in: target.path)
    }

    func diffView(_ diffView: DiffView, askAbout code: AskCode) {
        guard let project, let target = store.target else { return }
        project.shownStore.askInPanel(about: code, in: target.path)
    }

    /// The file the diff shows, as Ask about file takes it; `nil` without one or for a commit's.
    func diffView(_ diffView: DiffView, didChangeModeTo mode: DiffMode) {
        header.modes.selectedIndex = Self.modes.firstIndex(of: mode) ?? 1
        pictures.mode = mode
        updateNoteInsets()
        keepKeyboardOffHiddenEditor()
    }
}

extension ReviewView: AskFirstDelegate {
    func askFirst(_ askFirst: AskFirst, ask question: StopQuestion, confirm: @escaping @MainActor () -> Void) {
        guard let window else { return }
        question.ask(in: window, onConfirm: confirm)
    }
}

// MARK: - Find

extension ReviewView: NSMenuItemValidation {
    /// Edit › Find… (⌘F) in the diff of a file with text.
    @objc func findInFile(_ sender: Any?) {
        guard canFind else { return }
        find.open()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(findInFile(_:)) ? canFind : true
    }

    private var canFind: Bool {
        !diffView.isHidden && !pictures.showsPictures
    }
}
