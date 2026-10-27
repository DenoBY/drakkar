import AppKit
import DrakkarCore
import DrakkarState

/// What the Review mode asks of the rest of the window.
@MainActor
struct ReviewActions {
    /// Shows Merge, Push and PR choices above the split button.
    var showEndMenu: (ReviewStore, WorkspaceModel, NSView) -> Void
    /// Opens a file of the reviewed copy in an editor tab, at a one-based line when given.
    var openFile: (URL, Int?) -> Void
    /// Opens a pull request in the browser.
    var openURL: (URL) -> Void
    /// Opens the Git log (⌘9) on a branch.
    var showLog: (String?) -> Void
    /// Brings another project forward in Review on one of its workspaces: the other half of a linked one.
    var openReview: (ProjectStore, WorkspaceModel) -> Void
}

/// The work area of the Review mode: header, the diff with notes, and the footer actions.
///
/// CHANGED FILES lives in the sidebar; this view fills it and takes the keyboard from it.
final class ReviewView: FlippedView, DiffViewDelegate {
    private let store: ReviewStore
    private weak var project: ProjectStore?
    private let actions: ReviewActions
    private let header = ReviewHeader()
    private let fileList: ReviewFileList
    private let diffView = DiffView(
        options: DiffView.Options(lines: .review, noteInset: ReviewMetrics.diffNoteInset, namesUnreadable: true)
    )
    private let footer = ReviewFooter()
    /// Over the files while a merge or rebase of the target stopped halfway in the workspace: Abort, Resolve….
    private let operationBar = OperationBar(.resolve)
    /// Over the diff of an agent file that was not carried.
    private let agentConflictBar = AgentFileConflictBar()
    private var liftsNotices = false
    private var empty: EmptyStateView?
    /// `fix-reattach has no changes against main.`, centred where the diff would be.
    private let emptyLine = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    /// Title and message of `empty`.
    private var emptyWords: [String]?
    private var loop: ObservationLoop?
    private var shownSelection: ReviewSelection?
    private var notes: [DiffLineID: LineNote] = [:]
    private var noteViews: [DiffLineID: NSView] = [:]
    private var editing: Editing?
    /// The file clicked in CHANGED FILES: its draft takes the keyboard when it opens again.
    private var draftKeyboardPath: String?

    /// The note being written in the file at `path` and where it is: its line, its saved note, the text
    /// of the row clicked and the picked rows of a new note on a range.
    private struct Editing {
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
        openMode = ReviewOpenModeFollow(project.app?.settings.reviewOpenMode ?? .diff)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        diffView.delegate = self
        diffView.mode = openMode.openingMode
        emptyLine.alignment = .center
        emptyLine.isHidden = true
        [header, operationBar, agentConflictBar, diffView, emptyLine, footer].forEach(addSubview)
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
            diffView.takeKeyboard()
        }
        fileList.onOtherKey = { [weak self] event in
            self?.handleKey(event) ?? false
        }
        fileList.menuEntries = { [weak self] scope in
            guard let self else { return [] }
            return ReviewTreeMenu.entries(scope, store: store, links: treeMenuLinks, keymap: keymap)
        }
        fileList.keymap = { [weak self] in self?.keymap ?? [:] }
        fileList.onTreeCommand = { [weak self, weak store] command, scope in
            guard let store else { return }
            ReviewTreeMenu.perform(command, scope, store: store, window: self?.window)
        }
        fileList.onRollback = { [weak store] scope in
            guard let store else { return }
            Task { await store.beginRollback(scope) }
        }
        fileList.onUnversionedFold = { [weak store] isOpen in store?.setUnversionedOpen(isOpen) }
        fileList.onAgentFilesFold = { [weak store] isOpen in store?.setAgentFilesOpen(isOpen) }
        header.modes.onChange = { [weak self] index in
            guard let self else { return }
            self.diffView.mode = Self.modes[index]
            self.updateNoteInsets()
            self.keepKeyboardOffHiddenEditor()
        }
        header.status.onPress = { [weak self] in self?.openAgent() }
        header.alsoIn.onPress = { [weak self] in self?.openLinkedReview() }
        header.linkChip.onPress = { [weak self] in self?.openLinkedReview() }
        header.compare.onUncommitted = { [weak store] in store?.compare(.uncommitted) }
        header.compare.onBase = { [weak self] anchor in self?.pressBase(anchor) }
        fileList.onProjectBase = { [weak self] prefix, anchor in
            Task { await self?.showBaseMenu(from: anchor, project: prefix) }
        }
        header.commits.onPress = { [weak self] in
            guard let self else { return }
            self.actions.showLog(self.store.target?.branch)
        }
        header.onPullRequest = { [weak self] url in self?.actions.openURL(url) }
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
            Task { await self.store.openConflicts(of: target) }
        }
        operationBar.onAbort = { [weak self] in
            guard let self else { return }
            if let stopped = store.stoppedInTargetProject {
                abortTargetProject(stopped.operation)
                return
            }
            guard let target = store.target, let shown = target.stoppedOperation else { return }
            let store = store
            // Abort undoes only the stop the user saw: the bar's, or the one the question names.
            Task { [weak self] in
                guard let question = await store.stoppedAbortQuestion(of: target) else {
                    await store.abortStopped(target, operation: shown)
                    return
                }
                guard let window = self?.window else { return }
                OperationAbortQuestion.ask(question.operation, changes: question.changes, in: window) {
                    Task { await store.abortStopped(target, operation: question.operation) }
                }
            }
        }
    }

    /// Abort of the bar over a workspace of several repositories: asks first when it loses something.
    private func abortTargetProject(_ shown: GitOperation) {
        let store = store
        Task { [weak self] in
            guard let question = await store.targetProjectAbortQuestion() else {
                await store.abortTargetProject(operation: shown)
                return
            }
            guard let window = self?.window else { return }
            OperationAbortQuestion.ask(question.operation, changes: question.changes, in: window) {
                Task { await store.abortTargetProject(operation: question.operation) }
            }
        }
    }

    // MARK: - Linked workspace

    /// The status link: the agent's tab, which for the member `claude` does not run in is the primary's.
    private func openAgent() {
        guard let target = store.target, let app = project?.app, let place = Self.primaryPlace(of: target, app: app)
        else {
            store.openAgentTab()
            return
        }
        app.select(place.project)
        place.project.open(place.workspace)
    }

    /// `Also in frontend: N files →` and the `⇄` chip: Review of the other member, in its project.
    private func openLinkedReview() {
        guard let target = store.target, let app = project?.app, let link = app.link(of: target),
            let other = link.others(than: target.path).first
        else { return }
        let open = actions.openReview
        LinkNames.withProject(at: other.projectRoot, app: app) { [weak app] store in
            // Re-check after a project opened: the member may be gone meanwhile.
            guard let model = LinkNames.workspace(at: other.worktree, in: store) else {
                app?.select(store)
                return
            }
            open(store, model)
        }
    }

    /// Returns where `claude` of a linked member other than the primary runs; `nil` for any other target.
    fileprivate static func primaryPlace(of target: WorkspaceModel, app: AppStore) -> LinkedWorkspacePlace? {
        guard let link = app.link(of: target), app.state(of: link) == .linked, !app.isLinkPrimary(target) else {
            return nil
        }
        return app.primaryWorkspace(of: target)
    }

    // MARK: - Render

    private func render() {
        guard let project, let target = store.target else { return }
        let files = store.files
        let notes = store.notes
        let selection = store.selection
        // As Settings promises, a new Open files as applies to the file shown at once.
        if let mode = openMode.take(project.app?.settings.reviewOpenMode ?? .diff) {
            diffView.switchMode(to: mode)
        }
        header.show(store: store, project: project, target: target)
        header.modes.selectedIndex = Self.modes.firstIndex(of: diffView.mode) ?? 1
        header.modes.isHidden = selection == nil
        // First, as a draft opened again or moved by a write changes the drafts read below in this pass.
        if selection != shownSelection { show(selection) }
        var counts: [String: Int] = [:]
        for note in notes { counts[note.note.path, default: 0] += 1 }
        let drafts = store.drafts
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
        if let stopped = store.stoppedInTargetProject {
            showOperation(stopped.operation, project: stopped.name)
        } else {
            showOperation(store.canMerge(target) ? target.stoppedOperation : nil)
        }
        showAgentConflict(store.selectedAgentConflict, base: agentFiles.baseName, copy: store.name(of: target))
        fileList.show(
            files,
            projects: store.treeProjects,
            tracked: store.groups.tracked.count,
            selected: selection?.file.path,
            notes: counts,
            drafts: draftHints,
            unversionedOpen: store.isUnversionedOpen,
            isLoading: store.isLoading
        )
        footer.show(store: store, project: project, target: target, notes: notes, drafts: drafts.count)
        footer.isHidden = !store.showsFooter
        diffView.rollsBackBlocks = store.rollsBackBlocks
        diffView.rollbackRefusal = store.blockRollbackRefusal
        showNotes(notes.filter { $0.note.path == selection?.file.path })
        updateEmptyState(target: target, isEmpty: store.groups.tracked.isEmpty && selection == nil && !store.isLoading)
        reloadWhenChanged(project, target)
        needsLayout = true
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
        let isSameFile = shownSelection != nil && selection?.file.path == shownSelection?.file.path
        shownSelection = selection
        if !isSameFile {
            editing = nil
            noteViews = [:]
            notes = [:]
        }
        diffView.document = selection.map { DiffDocument(diff: $0.diff, newFileLines: $0.newFileLines) }
        if isSameFile {
            // More lines may widen the number column the kept notes line up with.
            updateNoteInsets()
            followEditedLine()
        } else if let path = selection?.file.path {
            reopenDraft(inFile: path)
        }
    }

    /// Reads the changes again after git saw the copy change (the same refresh the sidebar counts come from).
    ///
    /// A hidden Review only notes it: the changes are read when it shows again.
    private func reloadWhenChanged(_ project: ProjectStore, _ target: WorkspaceModel) {
        var signature = [
            target.gitRevision, target.additions, target.deletions, target.changedFiles,
            target.isMain ? project.uncommittedCount : target.uncommittedCount ?? -1, target.isMerged ? 1 : 0,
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

    private var isShownInWindow: Bool {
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
        let base = store.compareBase ?? (store.showsProjects ? "its bases" : store.mainBranch)
        // Each project of a workspace of several went into its own branch: `main and develop`.
        var branches: [String] = []
        for slice in store.projects where !branches.contains(slice.mergeBranch) { branches.append(slice.mergeBranch) }
        let into =
            store.isGroup(target) && !branches.isEmpty
            ? branches.joined(separator: " and ") : store.mergeTarget(of: target).name
        let reason =
            target.isMerged && !target.isMain
            ? "Everything in \(name) is in \(into) now."
            : (store.comparison == .sinceBase
                ? "\(name) has no changes against \(base)."
                : "\(name) has no uncommitted changes.")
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

    /// Keeps the notices above the footer while it is shown.
    private func liftNotices() {
        guard let window, let host = OverlayHost.of(window) else { return }
        if !footer.isHidden && !isHiddenOrHasHiddenAncestor {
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
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        liftNotices()
        reloadIfStale()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        // A closed project takes the view out of the window: the lift must not outlive the footer.
        if newWindow !== window, liftsNotices, let window, let host = OverlayHost.of(window) {
            host.noticeLift = 0
            liftsNotices = false
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reloadIfStale()
    }

    override func layout() {
        super.layout()
        liftNotices()
        let headerHeight = ReviewMetrics.headerHeight
        let footerHeight = footer.isHidden ? 0 : ReviewMetrics.footerHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        footer.frame = NSRect(x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight)
        let operationHeight = operationBar.isHidden ? 0 : operationBar.height(forWidth: bounds.width)
        operationBar.frame = NSRect(x: 0, y: headerHeight, width: bounds.width, height: operationHeight)
        let barTop = headerHeight + operationHeight
        let barHeight = agentConflictBar.isHidden ? 0 : ReviewMetrics.agentConflictBarHeight
        agentConflictBar.frame = NSRect(x: 0, y: barTop, width: bounds.width, height: barHeight)
        let bodyTop = barTop + barHeight
        let bodyHeight = max(0, bounds.height - bodyTop - footerHeight)
        let diffX: CGFloat = 0
        let diffWidth = bounds.width
        // No file header row: CHANGED FILES already names the file, its status and counts.
        diffView.frame = NSRect(x: diffX, y: bodyTop, width: diffWidth, height: bodyHeight)
        let hasFile = shownSelection != nil && empty == nil && emptyLine.isHidden
        diffView.isHidden = !hasFile
        empty?.frame = NSRect(x: diffX, y: bodyTop, width: diffWidth, height: bodyHeight)
        place(emptyLine, x: diffX, top: bodyTop, height: bodyHeight, width: diffWidth)
        resizeNotes()
    }

    // MARK: - Notes

    private func showNotes(_ fileNotes: [LineNote]) {
        var wanted: [DiffLineID: LineNote] = [:]
        for note in fileNotes { wanted[note.rowID] = note }
        diffView.noteLines = Set(wanted.keys).union(editing.map { [$0.line] } ?? [])
        diffView.outdatedNoteLines = Set(wanted.filter(\.value.isOutdated).keys)
        let changed = wanted.filter { notes[$0.key] != $0.value }.map(\.key)
        let removed = notes.keys.filter { wanted[$0] == nil }
        notes = wanted
        for line in removed where editing?.line != line {
            diffView.setAccessory(nil, below: line)
            noteViews[line] = nil
        }
        for line in changed where editing?.line != line {
            guard let note = wanted[line] else { continue }
            let view = SavedNoteView(
                text: note.note.text,
                lines: Self.rangeLabel(note.note),
                outdated: note.isOutdated ? note : nil,
                inset: noteInset
            )
            view.onEdit = { [weak self] in self?.beginEditing(line, note: self?.notes[line], rowText: nil) }
            view.onDelete = { [weak self] in self?.store.removeNote(note.id) }
            install(view, below: line)
        }
        // A note in lines folded away opens its fold, so no note is out of sight.
        if let document = diffView.document {
            for line in wanted.keys where document.isInGap(line) { diffView.reveal(line) }
        }
    }

    private func install(_ view: NSView, below line: DiffLineID) {
        view.frame.size = NSSize(width: noteWidth, height: height(of: view, width: noteWidth))
        noteViews[line] = view
        diffView.setAccessory(view, below: line)
    }

    private var noteWidth: CGFloat {
        max(0, diffView.bounds.width - diffView.changeMapWidth)
    }

    private func height(of view: NSView, width: CGFloat) -> CGFloat {
        if let saved = view as? SavedNoteView { return saved.height(forWidth: width) }
        if let editor = view as? NoteEditorView { return editor.height(forWidth: width) }
        return view.frame.height
    }

    private func resizeNotes() {
        var changed = false
        for view in noteViews.values {
            let height = height(of: view, width: noteWidth)
            if view.frame.height != height {
                view.frame.size.height = height
                changed = true
            }
        }
        if changed { diffView.accessoryLayoutDidChange() }
    }

    /// The code column of the diff, where a note's dot sits.
    private var noteInset: CGFloat {
        guard let selection = shownSelection else { return 0 }
        let numbers = selection.diff.hunks.flatMap(\.lines).flatMap { [$0.oldNumber ?? 0, $0.newNumber ?? 0] }
        let maxNumber = max(numbers.max() ?? 1, selection.newFileLines?.count ?? 0)
        let document = DiffDocument(diff: selection.diff, newFileLines: selection.newFileLines)
        let columns = DiffColumns(
            metrics: diffView.metrics,
            mode: diffView.mode,
            maxNumber: maxNumber,
            hasOldNumbers: document.hasOldNumbers,
            hasNewNumbers: document.hasNewNumbers
        )
        return columns.codeX - (diffView.mode == .final ? ReviewMetrics.finalNoteShift : 0)
    }

    private func updateNoteInsets() {
        let inset = noteInset
        for view in noteViews.values {
            (view as? SavedNoteView)?.inset = inset
            (view as? NoteEditorView)?.inset = inset
        }
        resizeNotes()
    }

    /// What a note being written is on, as its editor's caption says it: `line 53`, `lines 47–49`.
    private static func caption(of place: NoteDraft.Place) -> String {
        let note = place.note?.note
        let lines = place.range?.excerpt.lines ?? note?.endLine.map { (note?.line ?? $0)...$0 }
        return lines.map { $0.count > 1 ? "lines \($0.lowerBound)–\($0.upperBound)" : "line \($0.lowerBound)" }
            ?? "line \(place.line)"
    }

    /// `L47–49` before the text of a range note, `nil` for a one-line note.
    private static func rangeLabel(_ note: ReviewNote) -> String? {
        guard let end = note.endLine else { return nil }
        return end > note.line ? "L\(note.line)–\(end)" : "L\(note.line)"
    }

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
        actions.openFile(target.path.appending(path: file.path), line)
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

    func diffView(_ diffView: DiffView, didChangeModeTo mode: DiffMode) {
        header.modes.selectedIndex = Self.modes.firstIndex(of: mode) ?? 1
        updateNoteInsets()
        keepKeyboardOffHiddenEditor()
    }

    private func beginEditing(_ line: DiffLineID, note: LineNote?, rowText: String?, range: NoteRange? = nil) {
        // One draft per file: another line takes the keyboard back to it rather than opening a second editor.
        if focusDraft() { return }
        closeEditor()
        guard let path = shownSelection?.file.path else { return }
        var place = NoteDraft.Place(line: 0, onRemovedLine: false, rowText: rowText, note: note, range: range)
        place.lineID = line
        openEditor(Editing(path: path, place: place), text: note?.note.text ?? "", focus: true)
    }

    private func openEditor(_ editing: Editing, text: String, focus: Bool) {
        guard let target = store.target else { return }
        let outdated = outdatedNote(of: editing.place)
        let editor = NoteEditorView(
            text: text,
            agent: target.isMain && store.targetAgent == nil ? nil : "claude",
            lines: outdated?.changeWording ?? Self.caption(of: editing.place),
            inset: noteInset
        )
        editor.showChanged(outdated)
        self.editing = editing
        editor.onCancel = { [weak self] in self?.discardEditor() }
        editor.onSave = { [weak self] text in self?.saveNote(text) }
        editor.onResize = { [weak self] in self?.resizeNotes() }
        editor.onTextChange = { [weak self] in self?.keepDraft() }
        install(editor, below: editing.line)
        diffView.noteLines.insert(editing.line)
        if focus { DispatchQueue.main.async { [weak editor] in editor?.focus() } }
    }

    /// Puts the keyboard back in the open draft; false when the editor is empty or unchanged, so no draft.
    ///
    /// A draft whose line is folded away, or removed while Final is shown, is brought on screen first:
    /// the keyboard must never go into an editor the user cannot see.
    private func focusDraft() -> Bool {
        guard let editing, store.draft(inFile: editing.path) != nil,
            let editor = noteViews[editing.line] as? NoteEditorView
        else { return false }
        // Still a draft when its line cannot be shown: another note must not take its place.
        guard showLine(editing.line, leavingFinal: true), !editor.isHidden else { return true }
        editor.scrollToVisible(editor.bounds)
        editor.focus()
        return true
    }

    /// Makes a line one of the diff's rows, so the view below it shows.
    ///
    /// - Parameters:
    ///   - line: The line of the note being written.
    ///   - leavingFinal: Switches Final to Changes for a removed line, which Final does not show.
    /// - Returns: False when the line cannot be shown.
    private func showLine(_ line: DiffLineID, leavingFinal: Bool) -> Bool {
        if diffView.reveal(line) { return true }
        guard leavingFinal, diffView.mode == .final else { return false }
        diffView.switchMode(to: .changes)
        return diffView.reveal(line)
    }

    /// Takes the keyboard out of the note editor once its line is not on screen (another mode).
    private func keepKeyboardOffHiddenEditor() {
        guard let editing, let editor = noteViews[editing.line], editor.isHidden,
            (window?.firstResponder as? NSView)?.isDescendant(of: editor) == true
        else { return }
        window?.makeFirstResponder(diffView)
    }

    /// Hands the editor's text to the review as the file's draft, so it outlives the editor.
    private func keepDraft() {
        guard let editing, let editor = noteViews[editing.line] as? NoteEditorView else { return }
        store.keepDraft(NoteDraft(place: editing.place, text: editor.text), inFile: editing.path)
    }

    /// Lines of a file with a saved note, but for the note being edited.
    private func notedLines(inFile path: String, besides edited: LineNote?) -> Set<DiffLineID> {
        Set(store.notes(inFile: path).filter { $0.id != edited?.id }.map(\.rowID))
    }

    /// Opens the draft of a file shown again on its line with its text.
    ///
    /// The draft takes the keyboard, caret at the end, when the file was clicked or the diff had the
    /// keyboard: the user came back to write. Arrows in CHANGED FILES only pass by, so the keyboard
    /// stays in the list.
    private func reopenDraft(inFile path: String) {
        let takesKeyboard = draftKeyboardPath == path || diffView.hasKeyboard
        draftKeyboardPath = nil
        guard let draft = store.draft(inFile: path), let document = diffView.document else { return }
        let noted = notedLines(inFile: path, besides: draft.place.note)
        let editing = Editing(path: path, place: document.settle(following(draft.place), notedLines: noted))
        openEditor(editing, text: draft.text, focus: false)
        // The file comes back with its folds closed and maybe in Final: the editor must show.
        _ = showLine(editing.line, leavingFinal: true)
        keepDraft()
        // After the click is done: the list takes the keyboard once it has reported the file.
        guard takesKeyboard else { return }
        DispatchQueue.main.async { [weak self] in
            // Another file may be shown by then: focus only the draft this reopen chose.
            guard let self, self.editing?.path == path else { return }
            _ = self.focusDraft()
        }
    }

    /// Keeps the note being written on its code after the file was read again (``DiffDocument/settle(_:notedLines:)``).
    private func followEditedLine() {
        guard let editing, let document = diffView.document else { return }
        let noted = notedLines(inFile: editing.path, besides: editing.place.note)
        let settled = Editing(
            path: editing.path,
            place: document.settle(following(editing.place), notedLines: noted)
        )
        if settled.line != editing.line, let editor = noteViews[editing.line] as? NoteEditorView {
            let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: editor) == true
            diffView.setAccessory(nil, below: editing.line)
            noteViews[editing.line] = nil
            // A saved note on the line left comes back on the next render.
            notes[editing.line] = nil
            diffView.noteLines.remove(editing.line)
            install(editor, below: settled.line)
            diffView.noteLines.insert(settled.line)
            if hadKeyboard { editor.focus() }
        }
        if let editor = noteViews[settled.line] as? NoteEditorView {
            // A write may have changed the code of the note being edited, or brought it back.
            let outdated = outdatedNote(of: settled.place)
            editor.lines = outdated?.changeWording ?? Self.caption(of: settled.place)
            if (editor.changed == nil) != (outdated == nil) {
                editor.showChanged(outdated)
                resizeNotes()
            }
        }
        self.editing = settled
        // A write may close the fold the line was opened in, or move the note into one; the mode stays
        // as the user left it.
        _ = showLine(settled.line, leavingFinal: false)
        keepKeyboardOffHiddenEditor()
        if settled.place != editing.place { keepDraft() }
    }

    /// The saved note a draft edits, as it is now, when its code changed: its editor keeps the quote.
    private func outdatedNote(of place: NoteDraft.Place) -> LineNote? {
        guard let edited = place.note else { return nil }
        let saved = store.notes.first { $0.id == edited.id } ?? edited
        return saved.isOutdated ? saved : nil
    }

    /// The place of a draft that edits a saved note, moved under the row the note shows under now: a write
    /// in the file may have moved the note with its code.
    private func following(_ place: NoteDraft.Place) -> NoteDraft.Place {
        guard let edited = place.note, let saved = store.notes.first(where: { $0.id == edited.id }) else {
            return place
        }
        var place = place
        place.lineID = saved.rowID
        return place
    }

    private func saveNote(_ text: String) {
        guard let editing, let selection = shownSelection else { return }
        let line = editing.line
        let place = editing.place
        store.discardDraft(inFile: editing.path)
        closeEditor()
        if let existing = place.note {
            if store.notes.contains(where: { $0.id == existing.id }) {
                store.updateNote(existing.id, text: text)
            } else {
                // Sent or cleared while it was being edited: it comes back as it was, under its row now.
                var restored = existing
                restored.rowLine = place.line
                restored.onRemovedLine = place.onRemovedLine
                if restored.note.endLine == nil {
                    restored.note.line = place.line
                    restored.note.isOnRemovedLine = place.onRemovedLine
                }
                store.restoreNote(restored, text: text)
            }
            return
        }
        if let range = place.range {
            store.addRangeNote(
                range.excerpt,
                block: range.block,
                rowLine: place.line,
                onRemovedLine: place.onRemovedLine,
                text: text
            )
            // The range is noted: the cursor stays on the note's line, the selection goes.
            diffView.placeCursor(on: line)
            return
        }
        let number = place.line
        let code =
            place.rowText ?? selection.newFileLines.flatMap {
                $0.indices.contains(number - 1) ? $0[number - 1] : nil
            } ?? ""
        store.addNote(
            path: selection.file.path,
            line: number,
            onRemovedLine: place.onRemovedLine,
            code: code,
            text: text
        )
    }

    /// Cancel or Esc: the note being written goes, and its draft with it.
    private func discardEditor() {
        guard let editing else { return }
        store.discardDraft(inFile: editing.path)
        closeEditor()
    }

    /// Takes the editor off its line; a draft stays with the review and opens again with its file.
    private func closeEditor() {
        guard let editing else { return }
        self.editing = nil
        let line = editing.line
        diffView.setAccessory(nil, below: line)
        noteViews[line] = nil
        // The saved note under it comes back on the next render.
        notes[line] = nil
        diffView.noteLines.remove(line)
        render()
        window?.makeFirstResponder(diffView)
    }

    // MARK: - Actions

    private func wireFooter() {
        footer.send.onPress = { [weak store] in store?.sendNotes() }
        footer.copy.onPress = { [weak self] in self?.copyNotes(from: self?.footer.copy) }
        footer.copyMain.onPress = { [weak self] in self?.copyNotes(from: self?.footer.copyMain) }
        footer.clear.onPress = { [weak store] in store?.clearNotes() }
        footer.delete.onPress = { [weak self] in self?.beginDelete() }
        footer.openTerminal.onPress = { [weak self] in
            guard let self, let target = self.store.target else { return }
            self.project?.openShell(in: target)
        }
        footer.deleteMerged.onPress = { [weak self] in self?.beginDelete() }
        footer.more.onPress = { [weak self] in self?.showNoteMenu() }
        footer.split.main.onPress = { [weak store] in
            guard let store, let target = store.target else { return }
            Task { await store.beginMerge(target) }
        }
        footer.split.more.onPress = { [weak self] in
            guard let self, let target = self.store.target else { return }
            self.actions.showEndMenu(self.store, target, self.footer.split)
        }
        footer.resolveMine.onPress = { [weak store] in
            guard let store, let target = store.target else { return }
            store.showGroupConflict(of: target)
            Task { await store.resolveMyself() }
        }
        footer.askClaude.onPress = { [weak store] in
            guard let store, let target = store.target else { return }
            store.showGroupConflict(of: target)
            Task { await store.askAgentToResolve() }
        }
    }

    /// The "vs" side of the header: it switches to "vs", or, already there, opens the base list; each
    /// project of several picks its base on its own row instead.
    private func pressBase(_ anchor: NSView) {
        if store.comparison != .sinceBase {
            store.compare(.sinceBase)
        } else if !store.showsProjects {
            Task { await showBaseMenu(from: anchor) }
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
            item.isSelected = name == current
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

    /// Copy and Clear of the notes, above the ⋯ that stands in for them in a narrow footer.
    private func showNoteMenu() {
        guard let window else { return }
        let anchor = footer.more
        let entries: [MenuEntry] = [
            .item(MenuItem(footer.noteCopy.title, icon: .copy) { [weak self] in self?.copyNotes(from: nil) }),
            .item(MenuItem(footer.clear.title, icon: .close) { [weak store] in store?.clearNotes() }),
        ]
        let menu = PopupMenu(entries, width: ReviewMetrics.noteMenuWidth)
        let rect = anchor.convert(anchor.bounds, to: nil)
        let height = ReviewMetrics.menuPadding * 2 + Metrics.menuRowHeight * 2
        let top = NSPoint(x: rect.minX, y: rect.maxY + ReviewMetrics.endMenuGap + height)
        anchor.isOn = true
        menu.show(in: window, anchor: nil, placement: .at(top)) { [weak anchor] in anchor?.isOn = false }
    }

    private func beginDelete() {
        guard let target = store.target else { return }
        Task { await store.beginDelete(target) }
    }

    private func copyNotes(from button: ChromeButton?) {
        guard let markdown = store.notesMarkdown else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        if let button { footer.flashCopied(button) }
    }

    private var keymap: [String: String] {
        project?.app?.settings.keymap ?? [:]
    }

    private var treeMenuLinks: ReviewTreeMenu.Links {
        ReviewTreeMenu.Links(
            openFile: { [weak self] url in self?.actions.openFile(url, nil) },
            window: { [weak self] in self?.window }
        )
    }

    private func openSelectedFile() {
        guard let target = store.target, let file = shownSelection?.file, file.kind != .deleted else { return }
        actions.openFile(target.path.appending(path: file.path), nil)
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    /// `i` opens the file; the diff's own keys work from CHANGED FILES too.
    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if modifiers.isEmpty, event.shortcutCharacters == "i" {
            openSelectedFile()
            return true
        }
        return diffView.performCommandKey(event)
    }
}

// MARK: - Header

/// `● fix-reattach [ Uncommitted | vs main ▾ ]  PR #12 · open  +56 −8 · 3 files  2 commits ahead of main
/// needs you` and the view switch.
private final class ReviewHeader: Surface {
    let modes = ReviewModeSwitch([
        .init(title: "Whole file", key: "w"),
        .init(title: "Changes", key: "c"),
        .init(title: "Final", key: "f", hint: "The code as it will be: no +/−, markers in the margin"),
    ])
    let compare = ReviewCompareSwitch()
    let status = DottedLink(font: DesignTokens.Text.small.nsFont, color: Theme.Color.textBody)
    /// `2 commits ahead of main`: opens the Git log.
    let commits = DottedLink(font: DesignTokens.Text.small.nsFont, color: Theme.Color.textMuted)
    /// `⇄ frontend` after the name of a linked workspace, and `Also in frontend: 5 files →`.
    let linkChip = LinkChip()
    let alsoIn = DottedLink(font: DesignTokens.Text.small.nsFont, color: Theme.Color.accentText)
    var onPullRequest: ((URL) -> Void)?
    private let dot = StatusDotView(.idle, diameter: Metrics.dotLarge)
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    /// `in fix-reattach` after an agent's copy: the copy it was made from.
    private let parent = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let pullRequest = PullRequestChip()
    private let stats = TextLabel("", font: ReviewType.mono12, color: Theme.Color.textMuted)
    /// The parts left of the view switch that `show` asks for; `layout` hides what does not fit.
    private var shown: Set<ObjectIdentifier> = []

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.bottom]
        pullRequest.onOpen = { [weak self] url in self?.onPullRequest?(url) }
        [dot, name, linkChip, parent, compare, pullRequest, stats, commits, alsoIn, status, modes].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(store: ReviewStore, project: ProjectStore, target: WorkspaceModel) {
        let agentStatus = target.isMain ? project.mainStatus : project.status(of: target)
        dot.style = target.isMain || project.tab(for: target) != nil ? agentStatus.dotStyle : .idle
        if target.isMerged, agentStatus == .done { dot.style = .done }
        // Idle or no agent: no dot and no gap.
        dot.isHidden = dot.style == .idle || dot.style == .hidden
        dot.showsHalo = dot.style == .working
        name.stringValue = store.name(of: target)
        // An agent's copy names the copy it was made from; a child workspace its parent, `in login-redirect`,
        // whoever made it.
        let madeFrom =
            target.ownerName != nil
            ? target.parentPath.flatMap(project.workspace(at:)) : project.mergeParent(of: target)
        parent.stringValue = madeFrom.map { "in " + store.name(of: $0) } ?? ""
        parent.isHidden = madeFrom == nil
        let base = store.compareBase
        // Without a base there is nothing but uncommitted changes to show.
        compare.isHidden = !store.canCompareWithBase
        if let base {
            let found = store.foundBase
            compare.show(store.comparison, base: base, label: found?.name == base ? found?.label : nil)
        } else if store.canCompareWithBase {
            // Several projects, each against its own base on its row.
            compare.show(store.comparison, base: "base")
        }
        // As CHANGED FILES and the target chip count: untracked files left out.
        let groups = store.groups
        let counts =
            store.isTargetMerged
            ? RichText.counts(0, 0, font: ReviewType.mono12)
            : RichText.counts(groups.additions, groups.deletions, font: ReviewType.mono12)
        counts.add(
            " · " + ReviewNaming.plural(groups.tracked.count, "file", "files"),
            ReviewType.mono12,
            Theme.Color.textMuted
        )
        stats.attributedStringValue = counts.value
        stats.isHidden = store.files.isEmpty && !store.isTargetMerged
        let ahead = ReviewNaming.plural(store.commitsAhead, "commit", "commits")
        commits.isHidden = store.comparison != .sinceBase || store.commitsAhead == 0
        // Against the parent's branch the parent goes by its name, as in Merge into login-redirect.
        let into = store.mergeTarget(of: target)
        let baseName = into.isParent && base == into.branch ? into.name : base ?? ""
        commits.label.stringValue =
            store.comparesWithOwnRemote ? "\(ahead) not pushed" : "\(ahead) ahead of \(baseName)"
        commits.toolTip = nil
        if store.showsProjects {
            // Each project is ahead of its own base: the hint names them.
            commits.label.stringValue = "\(store.commitsAhead) ahead"
            commits.toolTip = store.projectsAheadHint
        }
        commits.needsDisplay = true
        // The switch says what your branch shows; a workspace links to its agent.
        status.isHidden = target.isMain
        status.label.stringValue = project.note(for: target)
        status.label.color =
            agentStatus == .needsYou && !target.isMain ? Theme.Color.statusWaiting : Theme.Color.textBody
        showLink(of: target, project: project)
        if store.isGroup(target), store.shownGroupConflict(of: target) != nil {
            // Until the conflict is resolved, the stopped merge outweighs the agent's word.
            dot.style = .error
            dot.isHidden = false
            dot.showsHalo = false
            status.label.stringValue = "merge stopped"
            status.label.color = Theme.Color.statusError
        }
        status.needsDisplay = true
        if store.showsProjects {
            // One chip for the projects' pull requests, `api#41 · web#17`; each part opens its own.
            let parts = store.projectPullRequests.map { project, request in
                PullRequestChip.Part(
                    text: "\(project)#\(request.number)",
                    hint: "\(project): PR #\(request.number) · \(request.word)",
                    url: request.url
                )
            }
            pullRequest.isHidden = parts.isEmpty
            pullRequest.show(parts)
        } else if let request = store.targetPullRequest {
            pullRequest.isHidden = false
            pullRequest.show([PullRequestChip.Part(text: "PR #\(request.number) · \(request.word)", url: request.url)])
        } else {
            pullRequest.isHidden = true
            pullRequest.show([])
        }
        shown = Set(leftViews.filter { !$0.isHidden }.map(ObjectIdentifier.init))
        needsLayout = true
    }

    /// The chip, `Also in frontend: N files →`, and for the member `claude` does not run in, the primary's
    /// agent in the dot and the status.
    private func showLink(of target: WorkspaceModel, project: ProjectStore) {
        guard let app = project.app, let link = app.link(of: target), app.state(of: link) == .linked,
            let other = link.others(than: target.path).first
        else {
            linkChip.isHidden = true
            alsoIn.isHidden = true
            return
        }
        let otherName = LinkNames.repository(other.projectRoot)
        linkChip.isHidden = false
        linkChip.show(project: otherName)
        alsoIn.isHidden = false
        let files =
            app.project(at: other.projectRoot).flatMap { LinkNames.workspace(at: other.worktree, in: $0) }
            .map { ": " + ReviewNaming.plural($0.changedFiles, "file", "files") } ?? ""
        alsoIn.label.stringValue = "Also in \(otherName)\(files) →"
        alsoIn.needsDisplay = true
        guard let place = ReviewView.primaryPlace(of: target, app: app) else { return }
        let primaryStatus = place.project.status(of: place.workspace)
        let hasTab = place.project.tab(for: place.workspace) != nil
        dot.style = hasTab ? primaryStatus.dotStyle : .idle
        dot.isHidden = dot.style == .idle || dot.style == .hidden
        dot.showsHalo = dot.style == .working
        status.label.stringValue = LinkNames.secondaryNote(
            place.project.noteNamingAgent(for: place.workspace),
            primary: LinkNames.repository(place.project.project.root)
        )
        status.label.color = primaryStatus == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textBody
    }

    /// The view switch stays whole on the right; the parts on its left end before it, giving up room as
    /// ``ReviewHeaderFit`` plans.
    override func layout() {
        super.layout()
        let gap = ReviewMetrics.headerGap
        let height = bounds.height
        let modesSize = modes.fittingSize
        let modesX = bounds.width - DesignTokens.Space.s16 - modesSize.width
        modes.frame = NSRect(
            x: modesX,
            y: (height - modesSize.height) / 2,
            width: modesSize.width,
            height: modesSize.height
        )
        var x = DesignTokens.Space.s16
        // Without a file shown there is no view switch: the left side has the whole header.
        let end = modes.isHidden ? bounds.width - DesignTokens.Space.s16 : modesX - gap
        let parts = leftParts()
        let widths = ReviewHeaderFit.plan(budget: end - x, parts: parts.map(\.1))
        var placedAny = false
        for ((view, part), width) in zip(parts, widths) {
            view.isHidden = width == nil
            if view === name { dot.isHidden = width == nil || !shown.contains(ObjectIdentifier(dot)) }
            guard var width else { continue }
            if placedAny { x += part.gap }
            placedAny = true
            if view === name, !dot.isHidden {
                place(dot, x: x, height: height)
                x += Self.dotLead
                width -= Self.dotLead
            }
            if view === linkChip {
                view.frame = NSRect(
                    x: x,
                    y: (height - LinkChipMetrics.height) / 2,
                    width: width,
                    height: LinkChipMetrics.height
                )
            } else if view is DottedLink {
                let linkHeight = view.fittingSize.height
                view.frame = NSRect(x: x, y: (height - linkHeight) / 2 + 1, width: width, height: linkHeight)
            } else {
                place(view, x: x, height: height, width: width)
            }
            x += width
        }
        // A shortened name is whole in its tooltip.
        name.toolTip = name.frame.width < name.fittingWidth ? name.stringValue : nil
        parent.toolTip = parent.frame.width < parent.fittingWidth ? parent.stringValue : nil
    }

    /// The dot before the name and the space after it.
    private static let dotLead = Metrics.dotLarge + DesignTokens.Space.s8

    /// Everything left of the view switch from the left, the dot and the name first.
    private var leftViews: [NSView] {
        [dot, name, linkChip, parent, compare, pullRequest, stats, commits, alsoIn, status]
    }

    /// The shown parts left of the view switch, as wide as they want to be, and how each gives up room:
    /// the links first from the end, then the counts and the PR chip, the parent and the link chip, the
    /// name with its dot, which the target chip of the sidebar repeats; the compare switch, a control,
    /// shortens its words last.
    private func leftParts() -> [(NSView, ReviewHeaderFit.Part)] {
        typealias Part = ReviewHeaderFit.Part
        let gap = ReviewMetrics.headerGap
        let text = ReviewHeaderFit.Give.shortensThenGoes(to: ReviewHeaderFit.textMinimum)
        let lead = shown.contains(ObjectIdentifier(dot)) ? Self.dotLead : 0
        let all: [(NSView, Part)] = [
            (name, Part(width: lead + name.fittingWidth, gap: 0, gives: text, rank: 3)),
            (linkChip, Part(width: linkChip.fittingWidth, gap: LinkChipMetrics.nameGap, gives: .goes, rank: 2)),
            (parent, Part(width: parent.fittingWidth, gap: DesignTokens.Space.s6, gives: text, rank: 2)),
            (
                compare,
                Part(width: compare.fittingSize.width, gap: gap, gives: .shortens(to: compare.minimumWidth), rank: 4)
            ),
            (pullRequest, Part(width: pullRequest.fittingSize.width, gap: gap, gives: .goes, rank: 1)),
            (stats, Part(width: stats.fittingWidth, gap: gap, gives: .goes, rank: 1)),
            (commits, Part(width: commits.fittingSize.width, gap: gap, gives: text, rank: 0)),
            (alsoIn, Part(width: alsoIn.fittingSize.width, gap: gap, gives: text, rank: 0)),
            (status, Part(width: status.fittingSize.width, gap: gap, gives: text, rank: 0)),
        ]
        return all.filter { $0.0 === name || shown.contains(ObjectIdentifier($0.0)) }
    }
}

/// `PR #12 · open`, or the pull requests of several projects in one chip, `api#41 · web#17`: a click on a
/// part opens its pull request in the browser.
private final class PullRequestChip: Surface {
    /// One pull request of the chip.
    struct Part: Equatable {
        var text: String
        var hint: String?
        var url: URL
    }

    var onOpen: ((URL) -> Void)?
    private let icon = IconView(.pullRequest, size: ReviewMetrics.prChipIcon, color: Theme.Color.statusWorking)
    private var parts: [Part] = []
    private var labels: [TextLabel] = []
    /// The `·` between the parts.
    private var dots: [TextLabel] = []

    init() {
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        showsPointingHand = true
        addSubview(icon)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `parts` in order; the same parts again change nothing.
    func show(_ parts: [Part]) {
        guard parts != self.parts else { return }
        self.parts = parts
        (labels + dots).forEach { $0.removeFromSuperview() }
        labels = parts.map { part in
            let label = TextLabel(part.text, font: ReviewType.mono12, color: Theme.Color.statusWorking)
            label.toolTip = part.hint
            return label
        }
        dots = parts.dropFirst().map { _ in TextLabel("·", font: ReviewType.mono12, color: Theme.Color.textMuted) }
        (labels + dots).forEach(addSubview)
        setAccessibilityLabel(parts.map(\.text).joined(separator: ", "))
        needsLayout = true
    }

    override var fittingSize: NSSize {
        let gap = DesignTokens.Space.s6
        let texts =
            (labels + dots).reduce(0) { $0 + $1.fittingWidth } + CGFloat(max(0, labels.count + dots.count - 1)) * gap
        let width = DesignTokens.Space.s8 * 2 + ReviewMetrics.prChipIcon + gap + texts
        return NSSize(width: width, height: ReviewMetrics.prChipHeight)
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s6
        var x = DesignTokens.Space.s8
        place(icon, x: x, height: bounds.height)
        x += ReviewMetrics.prChipIcon + gap
        for (index, label) in labels.enumerated() {
            if index > 0 {
                let dot = dots[index - 1]
                place(dot, x: x, height: bounds.height, width: dot.fittingWidth)
                x += dot.fittingWidth + gap
            }
            place(label, x: x, height: bounds.height, width: label.fittingWidth)
            x += label.fittingWidth + gap
        }
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        // A click off every part, on the icon or a dot, opens the nearest one before it.
        let index = labels.lastIndex { $0.frame.minX <= x } ?? 0
        guard parts.indices.contains(index) else { return }
        onOpen?(parts[index].url)
    }
}

// MARK: - Footer

/// The label of the notes in the footer: `● 4 notes in 2 files · 2 on changed lines · 1 draft`.
enum ReviewNotesLabel {
    /// Returns the label of `notes` and the count of drafts, or the hint to write one without notes.
    static func text(notes: [LineNote], drafts: Int) -> NSAttributedString {
        let font = DesignTokens.Text.small.nsFont
        let label = RichText().add("● ", font, Theme.Color.accent)
        guard !notes.isEmpty else {
            return label.add(
                "No notes yet · click a line number or press ↩" + draftCount(drafts),
                font,
                Theme.Color.textBody
            )
            .value
        }
        let files = Set(notes.map(\.note.path)).count
        label.add(
            ReviewNaming.plural(notes.count, "note", "notes") + " in " + ReviewNaming.plural(files, "file", "files"),
            font,
            Theme.Color.textBody
        )
        // Seen before Send: these go out with the code they were written on.
        let changed = notes.count(where: \.isOutdated)
        if changed > 0 {
            label.add(" · \(changed) on changed " + (changed == 1 ? "line" : "lines"), font, Theme.Color.textMuted)
        }
        return label.add(draftCount(drafts), font, Theme.Color.textBody).value
    }

    /// ` · 2 drafts`, empty without drafts: drafts are not sent, their count reminds of them before Send.
    private static func draftCount(_ drafts: Int) -> String {
        drafts > 0 ? " · " + ReviewNaming.plural(drafts, "draft", "drafts") : ""
    }
}

/// The actions under the diff: notes, and the ways a workspace ends; your branch has only the notes.
///
/// An agent's copy and an external worktree end only with Delete: Merge and Push are for workspaces.
private final class ReviewFooter: Surface {
    let send = ChromeButton("", style: .primary)
    let copy = ChromeButton("Copy as markdown", style: .secondary)
    let clear = ChromeButton("Clear notes", style: .plain)
    let delete = ChromeButton("Delete workspace…", style: .plain)
    let openTerminal = ChromeButton("Open terminal here", style: .secondary)
    let split = FooterSplitButton("Merge into main…", onMain: {}, onMore: { _ in })
    let copyMain = ChromeButton("Copy notes as markdown", style: .secondary)
    let deleteMerged = ChromeButton("Delete workspace…", style: .secondary)
    /// Resolve myself and Ask claude to resolve, after the merge of a workspace of several repositories
    /// stopped on a conflict in one of its projects.
    let resolveMine = ChromeButton("Resolve myself", style: .secondary)
    let askClaude = ChromeButton("Ask ✻ claude to resolve", style: .primary)
    /// Copy and Clear when the footer is too narrow for them.
    let more = ChromeButton(icon: .more, style: .secondary)
    private let notesLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let mergedDot = StatusDotView(.done, diameter: Metrics.dotMedium)
    private let mergedLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    /// Beside a grey Merge while a merge or rebase stopped in the workspace: `Finish or abort the merge of main
    /// first`.
    private let stoppedLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    /// Before the line of a merge of a workspace of several repositories that stopped on a conflict.
    private let stoppedDot = StatusDotView(.error, diameter: Metrics.dotMedium)
    private enum Kind { case workspace, merged, main, copy, conflict }
    private var kind = Kind.workspace
    /// Send's whole title; a narrow footer shows `Send` with it in the tooltip.
    private var sendTitle = ""
    private static let shortSend = "Send"
    /// Measures Send's titles without touching the shown button.
    private let sendMeasure = ChromeButton("", style: .primary)
    /// What `show` asks for; `layout` hides what does not fit.
    private var showsNotesLabel = false
    private var hasNotes = false
    /// How long a copy button says Copied.
    private static let copiedFor: Duration = .milliseconds(1500)
    /// The title a button returns to, its width held while it says Copied, and the timer.
    private var flashes: [ObjectIdentifier: Flash] = [:]
    private struct Flash {
        let title: String
        let width: CGFloat
        let task: Task<Void, Never>
    }

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        clear.textColor = Theme.Color.textMuted
        delete.textColor = Theme.Color.textMuted
        for button in [copy, copyMain, deleteMerged, openTerminal, more, resolveMine] {
            button.textColor = Theme.Color.textPrimary
        }
        more.setAccessibilityLabel("More note actions")
        split.more.toolTip = "Merge, push or create a PR"
        [
            notesLabel, send, copy, clear, delete, openTerminal, split, copyMain, more, mergedDot, mergedLabel,
            deleteMerged, stoppedLabel, stoppedDot, resolveMine, askClaude,
        ]
        .forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(store: ReviewStore, project: ProjectStore, target: WorkspaceModel, notes: [LineNote], drafts: Int) {
        kind = Self.kind(of: target, store: store)
        delete.isHidden = kind != .workspace && kind != .copy
        split.isHidden = kind != .workspace
        resolveMine.isHidden = kind != .conflict
        askClaude.isHidden = kind != .conflict
        stoppedDot.isHidden = kind != .conflict
        stoppedLabel.color = kind == .conflict ? Theme.Color.textBody : Theme.Color.textMuted
        resolveMine.isEnabled = !store.isRunning
        askClaude.isEnabled = !store.isRunning
        openTerminal.isHidden = kind != .copy
        let mergedViews: [NSView] = [mergedDot, mergedLabel, deleteMerged]
        mergedViews.forEach { $0.isHidden = kind != .merged }
        switch target.kind {
        case .agent:
            delete.title = "Delete agent worktree…"
        case .external:
            delete.title = "Delete…"
        case .main, .workspace, .legacyWorkspace:
            delete.title = "Delete workspace…"
        }
        // Note actions show only with notes; Send only when a running claude can take them.
        // Your branch has a footer only with notes, so its label never says "No notes yet".
        hasNotes = !notes.isEmpty
        showsNotesLabel = kind != .merged && (kind != .main || hasNotes)
        send.isHidden = kind == .merged || !hasNotes || store.targetAgent == nil
        notesLabel.attributedStringValue = ReviewNotesLabel.text(notes: notes, drafts: drafts)
        sendTitle = "Send to ✻ claude in \(store.name(of: target))"
        more.toolTip = "\(noteCopy.title), \(clear.title)"
        send.isEnabled = !store.isRunning
        let into = store.mergeTarget(of: target).name
        split.main.title = "Merge into \(into)…"
        let isGroup = store.isGroup(target)
        let block = isGroup ? store.groupMergeBlock(of: target) : target.mergeBlock
        let refusal = isGroup ? nil : store.targetMergeRefusal
        split.main.toolTip = block?.reason ?? refusal?.reason
        split.main.isEnabled = !store.isRunning && block == nil && refusal == nil
        switch block {
        case .stopped?, .stoppedIn?:
            stoppedLabel.stringValue = block?.reason ?? ""
            stoppedLabel.isHidden = kind != .workspace
        default:
            stoppedLabel.isHidden = true
        }
        split.more.isEnabled = !store.isRunning
        mergedLabel.stringValue = "merged into \(into) · nothing left to merge"
        if isGroup { showGroup(store: store, target: target) }
        needsLayout = true
    }

    /// `Merge 2 projects…`, a single project's `Merge into main…`, the conflict that stopped the last merge
    /// naming its project, and what the last merge put in.
    private func showGroup(store: ReviewStore, target: WorkspaceModel) {
        let slices = store.projectsWithCommits
        if store.targetProjects.count == 1 {
            split.main.title = "Merge into \(store.projects.first?.mergeBranch ?? store.mainBranch)…"
        } else {
            split.main.title = GroupFinishTitle.merge(store.groupFinishCount)
            split.main.toolTip =
                split.main.toolTip
                ?? slices.map { "Merge \($0.facts.branch ?? "") into \($0.mergeBranch) in \($0.project.name)" }
                .joined(separator: "; ")
        }
        if let summary = store.groupMergedSummary(of: target) {
            mergedLabel.stringValue = "merged · \(summary)"
        }
        guard kind == .conflict, let conflict = store.shownGroupConflict(of: target) else { return }
        stoppedLabel.stringValue = conflict.stoppedNote
        stoppedLabel.isHidden = false
    }

    /// The copy button of the notes: Copy as markdown, or Copy notes as markdown on your branch.
    var noteCopy: ChromeButton { kind == .main ? copyMain : copy }

    private static func kind(of target: WorkspaceModel, store: ReviewStore) -> Kind {
        if target.isMain { return .main }
        if !store.canMerge(target) { return .copy }
        guard store.isGroup(target) else { return store.isTargetMerged ? .merged : .workspace }
        if store.groupMergedSummary(of: target) != nil { return .merged }
        if store.shownGroupConflict(of: target) != nil { return .conflict }
        return .workspace
    }

    override func layout() {
        super.layout()
        let height = ReviewMetrics.footerButtonHeight
        let gap = ReviewMetrics.footerGap
        let top = (bounds.height - height) / 2
        var x = DesignTokens.Space.s16
        var right = bounds.width - DesignTokens.Space.s16
        func left(_ view: NSView, width: CGFloat? = nil) {
            guard !view.isHidden else { return }
            let width = width ?? self.width(of: view)
            if view is TextLabel || view is StatusDotView {
                place(view, x: x, height: bounds.height, width: width)
            } else {
                view.frame = NSRect(x: x, y: top, width: width, height: height)
            }
            x += width + gap
        }
        func trailing(_ view: NSView) {
            let width = self.width(of: view)
            right -= width
            view.frame = NSRect(x: right, y: top, width: width, height: height)
            right -= gap
        }
        // The notes and their actions take what the right side leaves, giving up room step by step.
        func layoutNotes() {
            let budget = right - x
            sendMeasure.title = sendTitle
            let full = sendMeasure.intrinsicContentSize.width
            sendMeasure.title = Self.shortSend
            let widths = ReviewFooterFit.Widths(
                label: showsNotesLabel ? notesLabel.fittingWidth : 0,
                send: send.isHidden ? nil : full,
                shortSend: sendMeasure.intrinsicContentSize.width,
                copy: width(of: noteCopy),
                clear: width(of: clear),
                more: ReviewMetrics.footerButtonHeight
            )
            let fit = ReviewFooterFit.plan(budget: budget, widths: widths, hasNotes: hasNotes, gap: gap)
            notesLabel.isHidden = !showsNotesLabel || fit.label == nil
            notesLabel.toolTip = (fit.label ?? 0) < widths.label ? notesLabel.stringValue : nil
            left(notesLabel, width: fit.label ?? 0)
            let title = fit.shortSend ? Self.shortSend : sendTitle
            if send.title != title { send.title = title }
            send.toolTip = fit.shortSend ? sendTitle : nil
            left(send, width: fit.shortSend ? widths.shortSend : full)
            let other = noteCopy === copy ? copyMain : copy
            other.isHidden = true
            noteCopy.isHidden = !hasNotes || fit.folds
            clear.isHidden = !hasNotes || fit.folds
            more.isHidden = !hasNotes || !fit.folds
            left(noteCopy)
            left(clear)
            left(more, width: ReviewMetrics.footerButtonHeight)
        }
        more.isHidden = true
        switch kind {
        case .conflict:
            trailing(askClaude)
            trailing(resolveMine)
            let full = width(of: stoppedLabel)
            let dotWidth = Metrics.dotMedium + DesignTokens.Space.s6
            let shown = min(full, max(0, right - x - dotWidth))
            right -= shown
            place(stoppedLabel, x: right, height: bounds.height, width: shown)
            stoppedLabel.toolTip = shown < full ? stoppedLabel.stringValue : nil
            right -= dotWidth
            place(stoppedDot, x: right, height: bounds.height, width: Metrics.dotMedium)
            right -= gap
            layoutNotes()
        case .workspace, .copy:
            if kind == .workspace { trailing(split) }
            if !stoppedLabel.isHidden {
                // The reason gives way to the notes' label before Delete does.
                let full = width(of: stoppedLabel)
                let shown = min(full, max(0, right - x - width(of: delete) - gap))
                right -= shown
                place(stoppedLabel, x: right, height: bounds.height, width: shown)
                stoppedLabel.toolTip = shown < full ? stoppedLabel.stringValue : nil
                right -= gap
            }
            trailing(delete)
            if kind == .copy { trailing(openTerminal) }
            layoutNotes()
        case .main:
            layoutNotes()
        case .merged:
            [notesLabel, send, copy, copyMain, clear].forEach { $0.isHidden = true }
            left(mergedDot, width: Metrics.dotMedium)
            x -= gap - DesignTokens.Space.s6
            trailing(deleteMerged)
            left(mergedLabel, width: max(0, min(width(of: mergedLabel), right - x)))
        }
    }

    /// Shows the check and "Copied" on a copy button for a moment at its usual width; a second
    /// call restarts the timer.
    func flashCopied(_ button: ChromeButton) {
        let key = ObjectIdentifier(button)
        let held = flashes[key]
        held?.task.cancel()
        let title = held?.title ?? button.title
        let width = held?.width ?? button.intrinsicContentSize.width
        button.title = "Copied"
        button.icon = .check
        button.textColor = Theme.Color.statusDone
        let task = Task { [weak self, weak button] in
            try? await Task.sleep(for: Self.copiedFor)
            guard !Task.isCancelled, let self, let button else { return }
            button.title = title
            button.icon = nil
            button.textColor = Theme.Color.textPrimary
            self.flashes[key] = nil
            self.needsLayout = true
        }
        flashes[key] = Flash(title: title, width: width, task: task)
        needsLayout = true
    }

    private func width(of view: NSView) -> CGFloat {
        if let held = flashes[ObjectIdentifier(view)] { return held.width }
        if let label = view as? TextLabel { return label.fittingWidth }
        if let button = view as? ChromeButton { return button.intrinsicContentSize.width }
        return view.fittingSize.width
    }
}
