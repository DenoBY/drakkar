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
    private let fileHeader = FileHeader()
    private let diffView = DiffView(options: DiffView.Options(lines: .review))
    private let footer = ReviewFooter()
    private var empty: EmptyStateView?
    /// Title and message of `empty`.
    private var emptyWords: [String]?
    private var loop: ObservationLoop?
    private var shownSelection: ReviewSelection?
    private var notes: [DiffLineID: LineNote] = [:]
    private var noteViews: [DiffLineID: NSView] = [:]
    private var editing: Editing?

    /// The line whose note is being written: its saved note, `nil` for a new one, the row clicked,
    /// and the picked rows of a new note on a range.
    private struct Editing {
        var line: DiffLineID
        var note: LineNote?
        var row: DiffRowLine?
        var range: DiffPick?
    }
    private var reloadSignature: [Int] = []

    /// Creates the work area; `fileList` is CHANGED FILES in the sidebar, which it fills and leads.
    init(store: ReviewStore, project: ProjectStore, fileList: ReviewFileList, actions: ReviewActions) {
        self.store = store
        self.project = project
        self.fileList = fileList
        self.actions = actions
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        diffView.delegate = self
        diffView.copyNoticePlacement = (ReviewMetrics.noticeBottom, ReviewMetrics.copyNotice)
        diffView.mode = project.app?.settings.reviewOpenMode == .final ? .final : .changes
        [header, fileHeader, diffView, footer].forEach(addSubview)
        fileList.onSelect = { [weak self] path in
            self?.closeEditor()
            self?.store.select(path)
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
            return ReviewTreeMenu.entries(scope, store: store, links: treeMenuLinks)
        }
        fileList.onRollback = { [weak store] scope in
            guard let store else { return }
            Task { await store.beginRollback(scope) }
        }
        header.modes.onChange = { [weak self] index in
            guard let self else { return }
            self.diffView.mode = Self.modes[index]
            self.updateNoteInsets()
        }
        header.status.onPress = { [weak store] in store?.openAgentTab() }
        header.onPullRequest = { [weak self] url in self?.actions.openURL(url) }
        fileHeader.edit.onPress = { [weak self] in self?.openSelectedFile() }
        wireFooter()
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static let modes: [DiffMode] = [.wholeFile, .changes, .final]

    // MARK: - Render

    private func render() {
        guard let project, let target = store.target else { return }
        let files = store.files
        let notes = store.notes
        let selection = store.selection
        header.show(store: store, project: project, target: target)
        header.modes.selectedIndex = Self.modes.firstIndex(of: diffView.mode) ?? 1
        header.modes.isHidden = selection == nil
        var counts: [String: Int] = [:]
        for note in notes { counts[note.note.path, default: 0] += 1 }
        fileList.show(files, selected: selection?.file.path, notes: counts, isLoading: store.isLoading)
        footer.show(store: store, project: project, target: target, notes: notes)
        footer.isHidden = !store.showsFooter
        if let selection {
            fileHeader.show(selection.file)
        }
        if selection != shownSelection {
            shownSelection = selection
            editing = nil
            diffView.document = selection.map { DiffDocument(diff: $0.diff, newFileLines: $0.newFileLines) }
            noteViews = [:]
        }
        showNotes(notes.filter { $0.note.path == selection?.file.path })
        updateEmptyState(target: target, isEmpty: files.isEmpty && !store.isLoading)
        reloadWhenChanged(project, target)
        needsLayout = true
    }

    /// Reads the changes again after git saw the copy change (the same refresh the sidebar counts come from).
    private func reloadWhenChanged(_ project: ProjectStore, _ target: WorkspaceModel) {
        let signature = [target.additions, target.deletions, project.uncommittedCount, target.isMerged ? 1 : 0]
        if reloadSignature.isEmpty {
            reloadSignature = signature
        } else if signature != reloadSignature {
            reloadSignature = signature
            store.reload()
        }
    }

    private func updateEmptyState(target: WorkspaceModel, isEmpty: Bool) {
        let hasError = store.loadError != nil
        guard isEmpty || hasError else {
            empty?.removeFromSuperview()
            empty = nil
            emptyWords = nil
            return
        }
        let title = hasError ? "Changes not read" : "Nothing to review"
        let reason =
            target.isMain
            ? "\(store.mainBranch) has no uncommitted changes."
            : (target.isMerged
                ? "Everything in \(target.name) is in \(store.mainBranch) now."
                : "\(target.name) has no changes against \(store.mainBranch).")
        let message = store.loadError ?? reason + "\n" + Self.whereToGo
        // Rebuilt only when the words change: every render would otherwise replace it.
        if empty != nil, emptyWords == [title, message] { return }
        empty?.removeFromSuperview()
        let view = EmptyStateView(title: title, message: message)
        addSubview(view, positioned: .below, relativeTo: footer)
        empty = view
        emptyWords = [title, message]
    }

    private static let whereToGo = "Pick a workspace in the list on the left, or see commits in the Git log (⌘9)."

    override func layout() {
        super.layout()
        let headerHeight = ReviewMetrics.headerHeight
        let footerHeight = footer.isHidden ? 0 : ReviewMetrics.footerHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        footer.frame = NSRect(x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight)
        let bodyTop = headerHeight
        let bodyHeight = max(0, bounds.height - headerHeight - footerHeight)
        let diffX: CGFloat = 0
        let diffWidth = bounds.width
        let fileHeaderHeight = ReviewMetrics.fileHeaderHeight
        fileHeader.frame = NSRect(x: diffX, y: bodyTop, width: diffWidth, height: fileHeaderHeight)
        diffView.frame = NSRect(
            x: diffX,
            y: bodyTop + fileHeaderHeight,
            width: diffWidth,
            height: max(0, bodyHeight - fileHeaderHeight)
        )
        let hasFile = shownSelection != nil && empty == nil
        fileHeader.isHidden = !hasFile
        diffView.isHidden = !hasFile
        empty?.frame = NSRect(x: diffX, y: bodyTop, width: diffWidth, height: bodyHeight)
        resizeNotes()
    }

    // MARK: - Notes

    private func lineID(_ note: LineNote) -> DiffLineID {
        note.onRemovedLine ? .old(note.rowLine) : .new(note.rowLine)
    }

    private func showNotes(_ fileNotes: [LineNote]) {
        var wanted: [DiffLineID: LineNote] = [:]
        for note in fileNotes { wanted[lineID(note)] = note }
        diffView.noteLines = Set(wanted.keys).union(editing.map { [$0.line] } ?? [])
        let changed = wanted.filter { notes[$0.key] != $0.value }.map(\.key)
        let removed = notes.keys.filter { wanted[$0] == nil }
        notes = wanted
        for line in removed where editing?.line != line {
            diffView.setAccessory(nil, below: line)
            noteViews[line] = nil
        }
        for line in changed where editing?.line != line {
            guard let note = wanted[line] else { continue }
            let view = SavedNoteView(text: note.note.text, lines: Self.rangeLabel(note.note), inset: noteInset)
            view.onEdit = { [weak self] in self?.beginEditing(line, note: self?.notes[line], row: nil) }
            view.onDelete = { [weak self] in self?.store.removeNote(note.id) }
            install(view, below: line)
        }
    }

    private func install(_ view: NSView, below line: DiffLineID) {
        view.frame.size = NSSize(width: noteWidth, height: height(of: view, width: noteWidth))
        noteViews[line] = view
        diffView.setAccessory(view, below: line)
    }

    private var noteWidth: CGFloat {
        max(0, diffView.bounds.width - DiffMetrics().changeMapWidth)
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
        let columns = DiffColumns(metrics: DiffMetrics(), mode: diffView.mode, maxNumber: maxNumber)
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

    /// `L47–49` before the text of a range note, `nil` for a one-line note.
    private static func rangeLabel(_ note: ReviewNote) -> String? {
        guard let end = note.endLine else { return nil }
        return end > note.line ? "L\(note.line)–\(end)" : "L\(note.line)"
    }

    func diffView(_ diffView: DiffView, didClickLineNumberOf line: DiffRowLine) {
        beginEditing(line.id, note: notes[line.id], row: line)
    }

    func diffView(_ diffView: DiffView, didAskNoteOn pick: DiffPick) {
        guard let last = pick.rows.last else { return }
        // One note per row: a range ending on a noted row edits that note.
        if let existing = notes[last.id] {
            beginEditing(last.id, note: existing, row: last)
        } else {
            beginEditing(last.id, note: nil, row: last, range: pick)
        }
    }

    func diffView(_ diffView: DiffView, openInEditorAt line: Int) {
        guard let target = store.target, let file = shownSelection?.file, file.kind != .deleted else { return }
        actions.openFile(target.path.appending(path: file.path), line)
    }

    func diffView(_ diffView: DiffView, stepFileBy offset: Int) {
        let files = store.files
        guard let current = shownSelection?.file.path, let index = files.firstIndex(where: { $0.path == current }),
            files.indices.contains(index + offset)
        else { return }
        closeEditor()
        store.select(files[index + offset].path)
    }

    func diffViewWantsToLeave(_ diffView: DiffView) -> Bool {
        // The sidebar may be hidden (⌘B): the keyboard then stays in the diff.
        guard !fileList.isHiddenOrHasHiddenAncestor else { return false }
        return window?.makeFirstResponder(fileList) ?? false
    }

    func diffView(_ diffView: DiffView, didChangeModeTo mode: DiffMode) {
        header.modes.selectedIndex = Self.modes.firstIndex(of: mode) ?? 1
        updateNoteInsets()
    }

    private func beginEditing(_ line: DiffLineID, note: LineNote?, row: DiffRowLine?, range: DiffPick? = nil) {
        closeEditor()
        guard let target = store.target else { return }
        let number: Int =
            switch line {
            case .old(let value), .new(let value): value
            }
        let lines =
            (range?.excerpt.lines ?? note?.note.endLine.map { (note?.note.line ?? $0)...$0 })
            .map { $0.count > 1 ? "lines \($0.lowerBound)–\($0.upperBound)" : "line \($0.lowerBound)" }
            ?? "line \(number)"
        let editor = NoteEditorView(
            text: note?.note.text ?? "",
            agent: target.isMain && store.targetAgent == nil ? nil : "claude",
            lines: lines,
            inset: noteInset
        )
        editing = Editing(line: line, note: note, row: row, range: range)
        editor.onCancel = { [weak self] in self?.closeEditor() }
        editor.onSave = { [weak self] text in self?.saveNote(text) }
        editor.onResize = { [weak self] in self?.resizeNotes() }
        install(editor, below: line)
        diffView.noteLines.insert(line)
        DispatchQueue.main.async { [weak editor] in editor?.focus() }
    }

    private func saveNote(_ text: String) {
        guard let editing, let selection = shownSelection else { return }
        let line = editing.line
        closeEditor()
        if let existing = editing.note {
            store.updateNote(existing.id, text: text)
            return
        }
        let (number, removed): (Int, Bool) =
            switch line {
            case .old(let value): (value, true)
            case .new(let value): (value, false)
            }
        if let range = editing.range {
            store.addRangeNote(range.excerpt, block: range.block, rowLine: number, onRemovedLine: removed, text: text)
            // The range is noted: the cursor stays on the note's line, the selection goes.
            diffView.placeCursor(on: line)
            return
        }
        let code =
            editing.row?.text ?? selection.newFileLines.flatMap {
                $0.indices.contains(number - 1) ? $0[number - 1] : nil
            } ?? ""
        store.addNote(path: selection.file.path, line: number, onRemovedLine: removed, code: code, text: text)
    }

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
        footer.deleteMerged.onPress = { [weak self] in self?.beginDelete() }
        footer.split.main.onPress = { [weak store] in
            guard let store, let target = store.target else { return }
            Task { await store.beginMerge(target) }
        }
        footer.split.more.onPress = { [weak self] in
            guard let self, let target = self.store.target else { return }
            self.actions.showEndMenu(self.store, target, self.footer.split)
        }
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

    private var treeMenuLinks: ReviewTreeMenu.Links {
        ReviewTreeMenu.Links(
            showDiff: { [weak self] path in
                self?.closeEditor()
                self?.store.select(path)
            },
            openFile: { [weak self] url in self?.actions.openFile(url, nil) }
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

/// `Review ● fix-reattach → main  PR #12 · open  +56 −8 · 3 files  claude · needs you` and the view switch.
private final class ReviewHeader: Surface {
    let modes = ReviewModeSwitch([
        .init(title: "Whole file", key: "a", hint: "Every line of the file, changes inline"),
        .init(title: "Changes", key: "a", hint: "Only changed hunks, the rest folded"),
        .init(title: "Final", key: "v", hint: "The code as it will be: no +/−, markers in the margin"),
    ])
    let status = DottedLink(font: DesignTokens.Text.small.nsFont, color: Theme.Color.textBody)
    var onPullRequest: ((URL) -> Void)?
    private let title = TextLabel("Review", font: ReviewType.strong, color: Theme.Color.textPrimary)
    private let dot = StatusDotView(.idle, diameter: Metrics.dotLarge)
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let arrow = TextLabel("→", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    private let base = BaseChip()
    private let pullRequest = PullRequestChip()
    private let stats = TextLabel("", font: ReviewType.mono12, color: Theme.Color.textMuted)
    private var pullRequestURL: URL?

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.bottom]
        status.toolTip = "Go to its tab"
        pullRequest.onPress = { [weak self] in
            guard let self, let url = self.pullRequestURL else { return }
            self.onPullRequest?(url)
        }
        [title, dot, name, arrow, base, pullRequest, stats, status, modes].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(store: ReviewStore, project: ProjectStore, target: WorkspaceModel) {
        let agentStatus = target.isMain ? project.mainStatus : project.status(of: target)
        dot.style = target.isMain || project.tab(for: target) != nil ? agentStatus.dotStyle : .idle
        if target.isMerged, agentStatus == .done { dot.style = .done }
        name.stringValue = store.name(of: target)
        base.label.stringValue = target.isMain ? "HEAD" : store.mainBranch
        let files = store.files
        let additions = files.reduce(0) { $0 + $1.additions }
        let deletions = files.reduce(0) { $0 + $1.deletions }
        let counts =
            store.isTargetMerged
            ? RichText.counts(0, 0, font: ReviewType.mono12)
            : RichText.counts(additions, deletions, font: ReviewType.mono12)
        counts.add(" · " + ReviewNaming.plural(files.count, "file", "files"), ReviewType.mono12, Theme.Color.textMuted)
        let isClean = files.isEmpty && !store.isLoading && store.loadError == nil && !store.isTargetMerged
        stats.attributedStringValue =
            isClean ? RichText().add("no changes", ReviewType.mono12, Theme.Color.textMuted).value : counts.value
        // Your clean branch has no "uncommitted changes" to speak of.
        status.isHidden = isClean && target.isMain
        status.label.stringValue = target.isMain ? "uncommitted changes" : project.note(for: target)
        status.label.color =
            agentStatus == .needsYou && !target.isMain ? Theme.Color.statusWaiting : Theme.Color.textBody
        status.needsDisplay = true
        if let request = store.targetPullRequest {
            pullRequest.isHidden = false
            pullRequest.label.stringValue = "PR #\(request.number) · \(request.word)"
            pullRequest.toolTip = "Open PR #\(request.number) on GitHub"
            pullRequestURL = request.url
        } else {
            pullRequest.isHidden = true
            pullRequestURL = nil
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let gap = ReviewMetrics.headerGap
        let height = bounds.height
        var x = DesignTokens.Space.s16
        place(title, x: x, height: height, width: title.fittingWidth)
        x += title.fittingWidth + gap + DesignTokens.Space.s2
        place(dot, x: x, height: height)
        x += Metrics.dotLarge + DesignTokens.Space.s8
        place(name, x: x, height: height, width: name.fittingWidth)
        x += name.fittingWidth + gap
        place(arrow, x: x, height: height, width: arrow.fittingWidth)
        x += arrow.fittingWidth + gap
        place(base, x: x, height: height)
        x += base.fittingSize.width + gap
        if !pullRequest.isHidden {
            place(pullRequest, x: x, height: height)
            x += pullRequest.fittingSize.width + gap
        }
        place(stats, x: x, height: height, width: stats.fittingWidth)
        x += stats.fittingWidth + gap
        let modesSize = modes.fittingSize
        let modesX = bounds.width - DesignTokens.Space.s16 - modesSize.width
        modes.frame = NSRect(
            x: modesX,
            y: (height - modesSize.height) / 2,
            width: modesSize.width,
            height: modesSize.height
        )
        let statusSize = status.fittingSize
        status.frame = NSRect(
            x: x,
            y: (height - statusSize.height) / 2 + 1,
            width: min(statusSize.width, max(0, modesX - gap - x)),
            height: statusSize.height
        )
    }
}

/// The mono chip of the base branch: `main`, `HEAD`.
private final class BaseChip: Surface {
    let label = TextLabel("", font: ReviewType.mono12, color: Theme.Color.textBody)

    init() {
        super.init(background: Theme.Color.surfaceSelected, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: label.fittingWidth + ReviewMetrics.baseChipPadding * 2, height: ReviewMetrics.baseChipHeight)
    }

    override func layout() {
        super.layout()
        place(label, x: ReviewMetrics.baseChipPadding, height: bounds.height, width: label.fittingWidth)
    }
}

/// `PR #12 · open`: opens the pull request in the browser.
private final class PullRequestChip: Surface {
    let label = TextLabel("", font: ReviewType.mono12, color: Theme.Color.statusWorking)
    var onPress: (() -> Void)?
    private let icon = IconView(.pullRequest, size: ReviewMetrics.prChipIcon, color: Theme.Color.statusWorking)

    init() {
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        showsPointingHand = true
        addSubview(icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        let width = DesignTokens.Space.s8 * 2 + ReviewMetrics.prChipIcon + DesignTokens.Space.s6 + label.fittingWidth
        return NSSize(width: width, height: ReviewMetrics.prChipHeight)
    }

    override func layout() {
        super.layout()
        let x = DesignTokens.Space.s8
        place(icon, x: x, height: bounds.height)
        place(
            label,
            x: x + ReviewMetrics.prChipIcon + DesignTokens.Space.s6,
            height: bounds.height,
            width: label.fittingWidth
        )
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }
}

// MARK: - File header

/// `M daemon/conn.py +31 −8` over the diff, with Edit i.
private final class FileHeader: Surface {
    let edit = ChromeButton("Edit", style: .outline)
    private let letter = TextLabel("", font: ReviewType.letter, color: Theme.Color.textMuted)
    private let path = TextLabel("", font: Typography.monoRow, color: Theme.Color.textMuted)
    private let stat = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        edit.keyHint = "i"
        edit.toolTip = "Open this file in the editor tab"
        [letter, path, stat, edit].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ file: ReviewFile) {
        letter.stringValue = file.letter
        letter.color = Self.letterColor(file.kind)
        let font = Typography.monoRow
        let text = RichText()
        if !file.folder.isEmpty { text.add(file.folder + "/", font, Theme.Color.textMuted) }
        text.add(file.name, font, Theme.Color.textPrimary)
        path.attributedStringValue = text.value
        var parts: [String] = []
        if file.isBinary { parts.append("binary") }
        if file.additions > 0 { parts.append("+\(file.additions)") }
        if file.deletions > 0 { parts.append("−\(file.deletions)") }
        stat.stringValue = parts.joined(separator: " ")
        edit.isEnabled = file.kind != .deleted
        needsLayout = true
    }

    static func letterColor(_ kind: FileChangeKind) -> RGBA {
        switch kind {
        case .added, .untracked, .copied: Theme.Color.statusDone
        case .deleted, .conflicted: Theme.Color.statusError
        case .modified, .renamed: Theme.Color.statusWorking
        }
    }

    override func layout() {
        super.layout()
        let gap = ReviewMetrics.headerGap
        var x = DesignTokens.Space.s16
        place(letter, x: x, height: bounds.height, width: letter.fittingWidth)
        x += letter.fittingWidth + gap - DesignTokens.Space.s4
        let editWidth = edit.intrinsicContentSize.width - DesignTokens.Space.s4
        let editX = bounds.width - DesignTokens.Space.s16 - editWidth
        edit.frame = NSRect(
            x: editX,
            y: (bounds.height - ReviewMetrics.editButtonHeight) / 2,
            width: editWidth,
            height: ReviewMetrics.editButtonHeight
        )
        let pathWidth = min(path.fittingWidth, max(0, editX - gap - x - stat.fittingWidth))
        place(path, x: x, height: bounds.height, width: pathWidth)
        x += pathWidth + gap - DesignTokens.Space.s4
        place(stat, x: x, height: bounds.height, width: stat.fittingWidth)
    }
}

// MARK: - Footer

/// The actions under the diff: notes, and the ways a workspace ends; your branch has only the notes.
private final class ReviewFooter: Surface {
    let send = ChromeButton("", style: .primary)
    let copy = ChromeButton("Copy as markdown", style: .secondary)
    let clear = ChromeButton("Clear notes", style: .plain)
    let delete = ChromeButton("Delete workspace…", style: .plain)
    let split = FooterSplitButton("Merge into main…", onMain: {}, onMore: { _ in })
    let copyMain = ChromeButton("Copy notes as markdown", style: .secondary)
    let deleteMerged = ChromeButton("Delete workspace…", style: .secondary)
    private let notesLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let mergedDot = StatusDotView(.done, diameter: Metrics.dotMedium)
    private let mergedLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private enum Kind { case workspace, merged, main }
    private var kind = Kind.workspace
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
        for button in [copy, copyMain, deleteMerged] {
            button.textColor = Theme.Color.textPrimary
        }
        send.toolTip = "Paste all notes as one markdown message into the agent prompt and switch to its tab"
        delete.toolTip = "Remove the worktree, its branch and the agent tab"
        deleteMerged.toolTip = delete.toolTip
        split.more.toolTip = "Merge, push or create a PR"
        [
            notesLabel, send, copy, clear, delete, split, copyMain, mergedDot, mergedLabel, deleteMerged,
        ]
        .forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(store: ReviewStore, project: ProjectStore, target: WorkspaceModel, notes: [LineNote]) {
        kind = target.isMain ? .main : (store.isTargetMerged ? .merged : .workspace)
        let workspaceViews: [NSView] = [delete, split]
        let mergedViews: [NSView] = [mergedDot, mergedLabel, deleteMerged]
        workspaceViews.forEach { $0.isHidden = kind != .workspace }
        mergedViews.forEach { $0.isHidden = kind != .merged }
        // Note actions show only with notes; Send only when a running claude can take them.
        // Your branch has a footer only with notes, so its label never says "No notes yet".
        let hasNotes = !notes.isEmpty
        notesLabel.isHidden = kind == .merged || (kind == .main && !hasNotes)
        copy.isHidden = kind != .workspace || !hasNotes
        clear.isHidden = kind == .merged || !hasNotes
        copyMain.isHidden = kind != .main || !hasNotes
        send.isHidden = kind == .merged || !hasNotes || store.targetAgent == nil
        let files = Set(notes.map(\.note.path)).count
        let font = DesignTokens.Text.small.nsFont
        let label = RichText().add("● ", font, Theme.Color.accent)
        label.add(
            notes.isEmpty
                ? "No notes yet · click a line number or press ↩"
                : ReviewNaming.plural(notes.count, "note", "notes") + " in "
                    + ReviewNaming.plural(files, "file", "files"),
            font,
            Theme.Color.textBody
        )
        notesLabel.attributedStringValue = label.value
        send.title = "Send to ✻ claude in \(store.name(of: target))"
        send.isEnabled = !store.isRunning
        split.main.title = "Merge into \(store.mainBranch)…"
        split.main.toolTip = "Merge \(target.branch ?? target.name) into \(store.mainBranch) on this Mac"
        split.main.isEnabled = !store.isRunning
        split.more.isEnabled = !store.isRunning
        mergedLabel.stringValue = "merged into \(store.mainBranch) · nothing left to merge"
        needsLayout = true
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
        switch kind {
        case .workspace:
            left(notesLabel)
            left(send)
            left(copy)
            left(clear)
            trailing(split)
            trailing(delete)
        case .main:
            left(notesLabel)
            left(send)
            left(copyMain)
            left(clear)
        case .merged:
            left(mergedDot, width: Metrics.dotMedium)
            x -= gap - DesignTokens.Space.s6
            left(mergedLabel)
            trailing(deleteMerged)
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
