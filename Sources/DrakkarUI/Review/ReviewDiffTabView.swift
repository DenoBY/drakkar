import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The tab of a changed file of a copy: its diff with notes under a line with its name and the view switch.
///
/// The notes are the copy's, kept by its review: closing the tab or showing another file in it leaves them.
final class ReviewDiffTabView: FlippedView, CustomTabView {
    let screen: ReviewScreen
    private let tab: TabModel
    private let header = ReviewDiffHeader()
    let diffView = DiffView(
        options: DiffView.Options(lines: .review, noteInset: ReviewMetrics.diffNoteInset, namesUnreadable: true)
    )
    /// Over the diff while it shows a changed image or PDF: its versions as pictures.
    private let pictures = ReviewPictureCompare()
    private lazy var find = ReviewFind(diff: diffView)
    /// Over the diff of an agent file that was not carried.
    private let agentConflictBar = AgentFileConflictBar()
    /// Over the diff while the project has not said whether its language servers may start: Start, Not now.
    let permissionBar = ServerPermissionBar()
    /// `conn.py has no changes against main.`, centred where the diff would be.
    private let emptyLine = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    private var failure: EmptyStateView?
    /// Why the changes were not read, as `failure` says it.
    private var failureReason: String?
    private var loop: ObservationLoop?
    private(set) var changes: ReviewChanges?
    var shownSelection: ReviewSelection?
    private var shownDiff: ReviewDiffTab?
    var notes: [DiffLineID: LineNote] = [:]
    var noteViews: [DiffLineID: NSView] = [:]
    var editing: Editing?
    /// The project's files, whose language servers the ⌘-hover link asks.
    weak var files: FilesStore?
    /// The file shown, as Review holds it on its language server.
    var heldFile: ReviewedFile?
    private var openMode: ReviewOpenModeFollow
    /// The tab came forward while its diff was still read.
    private var wantsKeyboard = false

    /// The note being written in the file at `path` and where it is: its line, its saved note, the text
    /// of the row clicked and the picked rows of a new note on a range.
    struct Editing {
        var path: String
        var place: NoteDraft.Place

        var line: DiffLineID { place.lineID }
    }

    init(tab: TabModel, screen: ReviewScreen) {
        self.tab = tab
        self.screen = screen
        openMode = ReviewOpenModeFollow(screen.project?.windowApp?.settings.reviewOpenMode ?? .diff)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        diffView.delegate = self
        diffView.definitions = self
        diffView.mode = openMode.openingMode
        pictures.mode = diffView.mode
        pictures.keymap = { [weak screen] in screen?.keymap ?? [:] }
        diffView.keymap = { [weak screen] in screen?.keymap ?? [:] }
        // swiftlint:disable:next empty_state_by_hand - one muted line in place of the diff, under its header
        emptyLine.alignment = .center
        emptyLine.isHidden = true
        permissionBar.isHidden = true
        permissionBar.onStart = { [weak screen] in screen?.project?.allowLanguageServers() }
        permissionBar.onNotNow = { [weak screen] in screen?.project?.postponeLanguageServers() }
        agentConflictBar.isHidden = true
        agentConflictBar.onUpdate = { [weak self] in self?.bringBase() }
        find.bar.isHidden = true
        find.onShowChange = { [weak self] in self?.needsLayout = true }
        header.modes.onChange = { [weak self] index in
            guard let self else { return }
            diffView.mode = DiffModeSegments.modes[index]
            modeChanged()
        }
        [header, agentConflictBar, permissionBar, find.bar, diffView, pictures, emptyLine].forEach(addSubview)
        screen.add(self)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The tab is in front and its window shows it.
    var isShownInWindow: Bool {
        window != nil && !isHiddenOrHasHiddenAncestor
    }

    func show(_ content: CustomTabContent) -> Bool {
        // The render follows the tab by itself.
        content.kind == ReviewDiffTab.kind
    }

    func takeKeyboard() {
        guard !diffView.isHidden else {
            // Brought forward before its diff was read: the diff takes the keyboard once it shows.
            wantsKeyboard = true
            return
        }
        if pictures.isHidden { diffView.takeKeyboard() } else { pictures.takeKeyboard() }
    }

    // MARK: - Render

    func render() {
        guard let diff = tab.reviewDiff, let project = screen.project else { return }
        let store = screen.store
        let changes = store.changes(showing: diff)
        if changes == nil {
            // Out of this pass, which reads what it changes: a tab of the last launch.
            DispatchQueue.main.async { [weak store] in _ = store?.readChanges(for: diff) }
        }
        self.changes = changes
        // As Settings promises, a new Open files as applies to the file shown at once.
        if let mode = openMode.take(project.windowApp?.settings.reviewOpenMode ?? .diff) {
            diffView.switchMode(to: mode)
        }
        find.bar.keymap = screen.keymap
        header.show(diff, workspace: store.otherWorkspaceName(in: tab))
        header.modes.selectedIndex = DiffModeSegments.modes.firstIndex(of: diffView.mode) ?? 1
        let selection = changes?.selection(of: diff.path)
        if selection != shownSelection || diff != shownDiff { show(selection, of: diff) }
        header.modes.isHidden = selection == nil
        if let changes {
            let notes = store.notebook.notes(inFile: diff.path, at: changes.notesPlace)
            showAgentConflict(changes.agentFiles.conflicts[diff.path], of: changes)
            let offline = screen.offline
            diffView.rollsBackBlocks = store.rollsBackBlocks(of: diff.path, in: changes)
            diffView.rollbackRefusal = offline?.refusal ?? store.blockRollbackRefusal(of: diff.path, in: changes)
            showNotes(notes)
            if isShownInWindow { changes.reloadWhenChanged() }
        }
        if files == nil { files = screen.actions.files() }
        showPermissionQuestion(project)
        showEmpty(diff, in: changes)
        needsLayout = true
        if wantsKeyboard, selection != nil { DispatchQueue.main.async { [weak self] in self?.takeWantedKeyboard() } }
    }

    private func takeWantedKeyboard() {
        layoutSubtreeIfNeeded()
        guard wantsKeyboard, isShownInWindow, !diffView.isHidden else { return }
        wantsKeyboard = false
        takeKeyboard()
    }

    /// Puts another file, or the same file read again, in the diff.
    private func show(_ selection: ReviewSelection?, of diff: ReviewDiffTab) {
        // The same file read again (an agent's write, a rollback, Add to git) keeps its notes and the
        // note being written: the diff keeps the views below its lines.
        // The same path in a commit and in the copy's changes is two files.
        let isSameFile = shownSelection != nil && selection != nil && diff == shownDiff
        shownSelection = selection
        shownDiff = diff
        if !isSameFile {
            editing = nil
            noteViews = [:]
            notes = [:]
        }
        diffView.revision = selection?.commit.map(GitText.short)
        diffView.source = diff.content.key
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
        if selection != nil { revealPendingDefinition() }
    }

    /// The yellow strip over the diff while it shows an agent file that was not carried.
    private func showAgentConflict(_ conflict: AgentFileConflict?, of changes: ReviewChanges) {
        if let conflict {
            agentConflictBar.show(
                conflict,
                base: changes.agentFiles.baseName,
                copy: screen.store.name(of: changes.copy)
            )
        }
        agentConflictBar.isHidden = conflict == nil
    }

    private func bringBase() {
        guard let changes, let path = tab.reviewDiff?.path, let conflict = changes.agentFiles.conflicts[path] else {
            return
        }
        Task { [store = screen.store] in await store.bringBase(into: conflict, of: changes) }
    }

    /// A failed read explains itself, a copy that went says so, and a file not changed any more says against what.
    private func showEmpty(_ diff: ReviewDiffTab, in changes: ReviewChanges?) {
        let reason = shownSelection == nil ? changes?.loadError : nil
        if reason != failureReason {
            failureReason = reason
            failure?.removeFromSuperview()
            failure = reason.map { EmptyStateView(title: "Changes not read", message: $0) }
            failure.map(addSubview)
        }
        if let folder = screen.store.goneCopy(of: diff) {
            emptyLine.stringValue = "\(folder) is gone. Its folder is no longer there."
            emptyLine.isHidden = shownSelection != nil
            return
        }
        guard let changes, shownSelection == nil, reason == nil, !changes.isReading(diff.path) else {
            emptyLine.isHidden = true
            return
        }
        emptyLine.stringValue =
            if let commit = changes.commit {
                "\(GitText.short(commit.hash)) does not change \(diff.name)."
            } else if let branch = changes.branch {
                "\(branch.shownName) does not change \(diff.name)."
            } else if changes.agentFiles.unreadable.contains(diff.path) {
                "\(diff.name) could not be read."
            } else if changes.comparison == .sinceBase {
                "\(diff.name) has no changes against \(changes.compareBase ?? "its base")."
            } else {
                "\(diff.name) has no uncommitted changes."
            }
        emptyLine.isHidden = false
    }

    // MARK: - Window

    override func viewDidHide() {
        super.viewDidHide()
        releaseHeldFile()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        changes?.reloadWhenChanged()
        holdShownFile()
        // A definition in the file this tab showed all along: nothing new to show renders it.
        if tab.reviewDiff?.path == shownSelection?.file.path { revealPendingDefinition() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { releaseHeldFile() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard isShownInWindow else { return }
        changes?.reloadWhenChanged()
        holdShownFile()
    }

    override func layout() {
        super.layout()
        var top: CGFloat = 0
        func stack(_ view: NSView, height: CGFloat) {
            view.frame = NSRect(x: 0, y: top, width: bounds.width, height: height)
            top += height
        }
        stack(header, height: ReviewMetrics.diffHeaderHeight)
        stack(agentConflictBar, height: agentConflictBar.isHidden ? 0 : ReviewMetrics.agentConflictBarHeight)
        stack(permissionBar, height: permissionBar.isHidden ? 0 : FilesMetrics.bannerHeight)
        let hasFile = shownSelection != nil
        // Find searches text: over pictures it waits, open, for the next file with text.
        let showsFind = find.isOpen && hasFile && !pictures.showsPictures
        find.bar.isHidden = !showsFind
        stack(find.bar, height: showsFind ? find.bar.height : 0)
        let body = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        diffView.frame = body
        diffView.isHidden = !hasFile
        // The diff stays under the pictures: its keys work from them, and it says why when nothing was read.
        pictures.frame = body
        pictures.isHidden = !hasFile || !pictures.showsPictures
        failure?.frame = body
        place(emptyLine, x: 0, top: body.minY, height: body.height, width: body.width)
        resizeNotes()
    }

    // MARK: - Keys

    private func openFile(at line: Int?) {
        guard let copy = changes?.copy, let file = shownSelection?.file, file.kind != .deleted else { return }
        // A commit's line is not the working copy's: the file opens as it is now.
        screen.actions.openFile(copy.path.appending(path: file.path), shownSelection?.commit == nil ? line : nil)
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    /// `i` opens the file; the diff's own keys, ⌘F and ⌘G work from CHANGED FILES too.
    func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if modifiers.isEmpty, event.shortcutCharacters == "i" {
            openFile(at: nil)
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

    private func modeChanged() {
        header.modes.selectedIndex = DiffModeSegments.modes.firstIndex(of: diffView.mode) ?? 1
        pictures.mode = diffView.mode
        updateNoteInsets()
        keepKeyboardOffHiddenEditor()
    }
}

extension ReviewDiffTabView: DiffViewDelegate {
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
        openFile(at: line)
    }

    func diffView(_ diffView: DiffView, stepFileBy offset: Int) {
        guard let changes, let current = shownSelection?.file.path, let path = changes.file(offset, from: current)
        else {
            return
        }
        closeEditor()
        screen.store.open(path, of: changes)
    }

    func diffViewWantsToLeave(_ diffView: DiffView) -> Bool {
        // The Changes panel may be closed: the keyboard then stays in the diff.
        guard let list = screen.fileList, list.window === window, !list.isHiddenOrHasHiddenAncestor else {
            return false
        }
        return list.takeKeyboard()
    }

    func diffView(_ diffView: DiffView, rollBack blocks: [ChangeBlock]) {
        guard let changes, let path = shownSelection?.file.path else { return }
        Task { [store = screen.store] in await store.rollBack(blocks, of: path, in: changes) }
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
        // A tab behind reads its file again too: only the code in front is asked about.
        guard isShownInWindow, let project = screen.project, let copy = changes?.copy else { return }
        let showsCopyLines = shownSelection?.commit == nil
        project.shownStore.askSelected(showsCopyLines ? diffView.selectedCode : nil, in: copy.path)
    }

    func diffView(_ diffView: DiffView, askAbout code: AskCode) {
        guard let project = screen.project, let copy = changes?.copy else { return }
        project.shownStore.askInPanel(about: code, in: copy.path)
    }

    func diffView(_ diffView: DiffView, didChangeModeTo mode: DiffMode) {
        modeChanged()
    }
}

// MARK: - Find

extension ReviewDiffTabView: NSMenuItemValidation {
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

// MARK: - Header

/// `conn.py` and the view switch over a diff in a tab; a file of another workspace than the one selected in the
/// sidebar has its name in front: `fix-reattach · conn.py`.
private final class ReviewDiffHeader: Surface {
    let modes = SegmentedControl(DiffModeSegments.all, selectedIndex: 1, size: .medium)
    private let name = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        name.lineBreakMode = .byTruncatingMiddle
        [name, modes].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ diff: ReviewDiffTab, workspace: String?) {
        let font = DesignTokens.Text.monoSmall.nsFont
        let text = RichText()
        if let workspace {
            text.add(workspace, font, Theme.Color.textBody).add(" · ", font, Theme.Color.textMuted)
        }
        text.add(diff.name, font, Theme.Color.textMuted)
        guard name.attributedStringValue != text.value else { return }
        name.attributedStringValue = text.value
        name.toolTip = diff.path
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // The band above the bottom divider.
        let height = bounds.height - 1
        let size = modes.fittingSize
        let modesX = bounds.width - DesignTokens.Space.s8 - size.width
        modes.frame = NSRect(x: modesX, y: (height - size.height) / 2, width: size.width, height: size.height)
        let x = DesignTokens.Space.s14
        let end = modes.isHidden ? bounds.width - x : modesX - ReviewMetrics.headerGap
        place(name, x: x, height: height, width: max(0, min(name.fittingWidth, end - x)))
    }
}

/// Whole file, Changes and Final of the switch over a diff, with their keys.
enum DiffModeSegments {
    static let modes: [DiffMode] = [.wholeFile, .changes, .final]
    static let all = [
        Segment("Whole file", key: "w"),
        Segment("Changes", key: "c"),
        Segment("Final", key: "f", hint: "The code as it will be: no +/−, markers in the margin"),
    ]
}
