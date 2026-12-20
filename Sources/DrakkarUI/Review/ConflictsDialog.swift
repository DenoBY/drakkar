import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Conflicts: the files a merge or rebase of the target into the workspace stopped on, and the synced files
/// that conflict, until each is resolved; then Commit and merge (or Continue and merge, Merge into main).
///
/// It follows the store while it stays open: a file resolved leaves the table, a rebase moves to its next stop,
/// and Merge… shows over it while the store holds a file open in it.
@MainActor
final class ConflictsDialog {
    let view: DialogView
    private weak var store: ReviewStore?
    private let generation: Int
    private var facts: ConflictsFacts
    private var selected: [String] = []
    private let body = ConflictsBody()
    private let table = ConflictsTable()
    private let bar = ConflictsRebaseBar()
    private let summary = DialogBox(padding: ReviewMetrics.resolvedInsets)
    private let checkbox = Checkbox("Delete workspace after merge", isOn: false)
    private let afterHint = DialogParts.note("")
    private let abort = ChromeButton("", style: .secondary)
    private let skip = ChromeButton("Skip commit", style: .secondary)
    private let close = ChromeButton("Close", style: .plain)
    private let main = ChromeButton("", style: .primary)
    /// Merge… over the dialog and the file it shows.
    private var editor: (path: String, view: DialogView)?
    /// The file whose result Apply handed to the store, not opened again while the store writes it.
    private var applying: String?
    private var loop: ObservationLoop?

    init(_ facts: ConflictsFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        generation = store.dialogGeneration
        view = DialogView(
            title: "Conflicts",
            accessory: Self.accessory(facts),
            width: ReviewMetrics.conflictsWidth,
            body: body,
            hint: [.close],
            buttons: [close],
            sizeKey: .conflicts
        )
        view.hintBesideLeadingButtons = true
        for button in [abort, skip] { button.textColor = Theme.Color.textPrimary }
        wire(store)
        loop = ObservationLoop { [weak self] in self?.follow() }
        // Merge… left open shows once the dialog is in its window.
        Task { [weak self] in self?.followEditor() }
    }

    /// `⑂ fix-reattach ← main`, or `⑂ fix-reattach onto main` for a rebase.
    private static func accessory(_ facts: ConflictsFacts) -> NSView {
        let joint =
            switch facts.stage {
            case .rebase, .rebased: " onto "
            case .merge, .syncedOnly: " ← "
            }
        return InlineRow([
            (IconView(.branch, size: ReviewMetrics.branchIcon, color: Theme.Color.statusRemote), 0),
            (
                TextLabel(
                    facts.workspace.name + joint + facts.into.name,
                    style: DesignTokens.Text.monoSmall,
                    color: Theme.Color.textMuted
                ), DesignTokens.Space.s6
            ),
        ])
    }

    private func wire(_ store: ReviewStore) {
        table.onResolve = { [weak self] resolve in self?.resolve(resolve) }
        table.merge.onPress = { [weak self] in self?.openEditor() }
        table.onSelect = { [weak self] paths in
            self?.selected = paths
            self?.render()
        }
        table.onOpen = { [weak self] path in
            self?.selected = [path]
            self?.render()
            self?.openEditor()
        }
        checkbox.onChange = { [weak store] on in store?.conflicts.setConflictsDeleteAfter(on) }
        abort.onPress = { [weak self] in self?.abortStop() }
        skip.onPress = { [weak self] in self?.skipCommit() }
        main.onPress = { [weak store] in Task { await store?.conflicts.finishConflicts() } }
        close.onPress = { [weak store] in store?.closeDialog() }
        view.onCancel = { [weak store] in store?.closeDialog() }
        view.onDefault = { [weak self] in self?.runDefault() }
    }

    // MARK: - Following the store

    private func follow() {
        guard let store else { return }
        guard store.dialogGeneration == generation, case .conflicts(let now) = store.dialog else {
            closeEditor()
            loop?.cancel()
            return
        }
        facts = now
        render()
        followEditor()
    }

    /// What the body shows.
    private enum Mode {
        /// The files still to resolve.
        case table
        /// Every file resolved, each with how.
        case summary
        /// The rebase finished and nothing is left: the merge is next.
        case finished
    }

    private var mode: Mode {
        switch facts.stage {
        case .rebase: .table
        case .merge, .syncedOnly: facts.isAllResolved ? .summary : .table
        case .rebased: facts.isAllResolved ? .finished : .table
        }
    }

    private func render() {
        let open = facts.open.map(\.path)
        selected = selected.filter(open.contains)
        if selected.isEmpty, let first = open.first { selected = [first] }
        let (left, right) = (facts.workspace.name, facts.into.name)
        table.show(facts.open, selected: selected, names: facts.names, actions: facts.actions(for: selected))
        checkbox.isOn = facts.deleteAfter
        afterHint.showMarked(
            facts.deleteAfter
                ? "Removes the folder and the branch; \(AgentKind.defaultAgent.mark) \(left) keeps its last screen."
                : "Off: the workspace and \(AgentKind.defaultAgent.mark) \(left) stay; the branch is merged."
        )
        var stopped: ConflictsRebaseBar?
        if case .rebase(let operation) = facts.stage {
            bar.show(operation, workspace: left, target: right)
            stopped = bar
        }
        body.set(bar: stopped, items: items())
        renderFooter()
        view.bodyDidResize()
    }

    private func items() -> [StackBody.Item] {
        let gap = DesignTokens.Space.s12
        let lead: StackBody.Item
        switch mode {
        case .table:
            if facts.stage == .rebased {
                lead = .init(
                    view: Self.done(finishedText),
                    gapBefore: 0,
                    height: CGFloat(DesignTokens.Text.body.lineHeight)
                )
            } else {
                lead = .init(view: Self.text(leadText), gapBefore: 0)
            }
            return [
                lead,
                .init(view: table, gapBefore: gap, stretches: true),
                .init(view: DialogParts.note(tableNote), gapBefore: gap),
            ] + deleteAfter
        case .summary:
            summary.set(facts.entries.map { (resolvedRow($0), ReviewMetrics.conflictsRow) })
            let all = plural(facts.entries.count, "file", "files")
            let text = "All \(all) resolved. \(facts.into.name) is still untouched."
            return [
                .init(view: Self.done(text), gapBefore: 0, height: CGFloat(DesignTokens.Text.body.lineHeight)),
                .init(view: summary, gapBefore: gap, stretches: true),
                .init(view: summaryNote(), gapBefore: gap),
            ] + deleteAfter
        case .finished:
            return [
                .init(view: Self.done(finishedText), gapBefore: 0, height: CGFloat(DesignTokens.Text.body.lineHeight))
            ]
                + deleteAfter
        }
    }

    /// The tick and the line under it, where Conflicts ends in the merge.
    private var deleteAfter: [StackBody.Item] {
        let shown =
            switch facts.stage {
            case .merge, .syncedOnly: mode == .summary
            case .rebase: facts.mainAction == .continueAndMerge
            case .rebased: true
            }
        guard shown else { return [] }
        return [
            .init(view: checkbox, gapBefore: DesignTokens.Space.s12, height: ReviewMetrics.checkboxRow),
            .init(view: afterHint, gapBefore: DesignTokens.Space.s2, indent: ReviewMetrics.checkboxHint),
        ]
    }

    private var leadText: String {
        let (left, right) = (facts.workspace.name, facts.into.name)
        switch facts.stage {
        case .merge:
            return
                "Merging \(right) into \(left) inside its workspace. \(right) stays untouched until Commit and merge."
        case .rebase:
            return "Replaying \(left)’s commits on top of \(right) inside its workspace. \(right) stays untouched "
                + "until the merge."
        case .rebased, .syncedOnly:
            return "Only synced files conflict, which git does not merge: Drakkar writes what you choose right "
                + "before Merge into \(right). \(right) stays untouched until then."
        }
    }

    /// The line once the rebase finished, with the commits it left out.
    private var finishedText: String {
        let skipped =
            facts.skipped > 0 ? ", " + plural(facts.skipped, "commit", "commits") + " skipped" : ""
        return "Rebase finished: \(facts.workspace.name) is on top of \(facts.into.name)\(skipped)."
    }

    private var tableNote: String {
        let open = facts.open.count
        let how = "Double-click opens Merge…; ⌘-click and ⇧-click select several."
        guard case .rebase = facts.stage else {
            let done = facts.entries.count - open
            let files = plural(open, "file", "files") + " with conflicts"
            return files + (done > 0 ? " · \(done) resolved" : "") + ". " + how
        }
        if open > 0 { return plural(open, "file", "files") + " of this commit with conflicts. " + how }
        return facts.mainAction == .continueAndMerge
            ? "All files of this commit resolved. Continue and merge commits it, finishes the rebase and "
                + "fast-forwards \(facts.into.name) to \(facts.workspace.name)."
            : "All files of this commit resolved. Continue commits it and replays the next ones."
    }

    /// What the main button does next, the merge commit's message in mono.
    private func summaryNote() -> TextLabel {
        let (left, right) = (facts.workspace.name, facts.into.name)
        let how =
            facts.way == .squash
            ? "squashes \(left) into one commit on \(right)"
            : "merges \(left) into \(right) as a merge commit"
        let label = DialogParts.note("")
        let small = DesignTokens.Text.small.nsFont
        let mono = DesignTokens.Text.monoLabel.nsFont
        let text = NSMutableAttributedString()
        if case .merge(let operation) = facts.stage {
            text.append(GitFormat.text("Commit and merge commits ", small, Theme.Color.textMuted))
            let message = "Merge branch '\(operation.incoming)' into \(facts.branch)"
            text.append(GitFormat.text(message, mono, Theme.Color.textMuted))
            text.append(GitFormat.text(" in the workspace, then ", small, Theme.Color.textMuted))
        } else {
            text.append(
                GitFormat.text(
                    "Merge into \(right) writes the synced files as you chose, then ",
                    small,
                    Theme.Color.textMuted
                )
            )
        }
        text.append(GitFormat.text("\(how), the way chosen in Merge into \(right).", small, Theme.Color.textMuted))
        label.attributedStringValue = text
        return label
    }

    /// A summary row: the file and how it was resolved.
    private func resolvedRow(_ entry: ConflictEntry) -> BoxRow {
        let parts = FilePath(entry.path)
        let (left, right) = (facts.workspace.name, facts.into.name)
        let how: (String, RGBA)
        switch facts.resolved[entry.path] {
        case .accepted(let side)?:
            let name = side == .branch ? left : right
            how =
                entry.change(on: side) == .deleted && entry.kind == nil
                ? ("deleted, as on \(name)", Theme.Color.textBody) : ("\(name)’s", Theme.Color.textBody)
        case .kept?: how = ("kept", Theme.Color.textBody)
        case .deleted?: how = ("deleted", Theme.Color.textBody)
        case .fileKept?: how = ("file kept", Theme.Color.textBody)
        case .folderKept?: how = ("folder kept", Theme.Color.textBody)
        case .linkKept?: how = ("link kept", Theme.Color.textBody)
        case .merged?: how = ("merged", Theme.Color.statusDone)
        case .outside?: how = ("resolved outside Drakkar", Theme.Color.textBody)
        case nil: how = ("", Theme.Color.textBody)
        }
        let tag: [BoxRow.Part] = entry.isSynced ? [.init(view: AgentFileTag())] : []
        return BoxRow(
            [
                .init(
                    view: FileIconView(
                        entry.kind == .submodule ? .folder : FileIconContent(fileName: parts.name),
                        outlineSize: ReviewMetrics.treeIcon
                    ),
                    width: FileIcon.slot,
                    gapBefore: 0
                ),
                .init(view: TextLabel(parts.name, font: Typography.row, color: Theme.Color.textPrimary)),
                .init(view: TextLabel(parts.folder, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)),
            ] + tag + [
                .init(view: NSView(), stretches: true),
                .init(view: TextLabel(how.0, style: DesignTokens.Text.small, color: how.1)),
            ]
        )
    }

    private static func text(_ text: String) -> TextLabel {
        TextLabel(text, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
    }

    /// Returns `text` after a green dot: the line that says nothing is left to resolve.
    private static func done(_ text: String) -> BoxRow {
        BoxRow([
            .init(view: StatusDotView(.done, diameter: ReviewMetrics.resolvedDot), gapBefore: 0),
            .init(view: Self.text(text), stretches: true),
        ])
    }

    // MARK: - Footer

    private func renderFooter() {
        let right = facts.into.name
        main.title =
            switch facts.mainAction {
            case .commitAndMerge?: "Commit and merge into \(right)"
            case .continueRebase?: "Continue"
            case .continueAndMerge?: "Continue and merge into \(right)"
            case .merge?, nil: "Merge into \(right)"
            }
        main.isEnabled = facts.mainActionBlock == nil
        main.toolTip = facts.mainActionBlock
        let mains = facts.mainAction == nil ? [] : [main]
        let leading: [ChromeButton]
        switch facts.stage {
        case .merge(let operation):
            abort.title = OperationText.abortTitle(operation)
            leading = [abort]
        case .rebase(let operation):
            abort.title = "Abort rebase"
            skip.isEnabled = operation.canSkip
            skip.toolTip = OperationText.skipHint(operation)
            leading = [abort, skip]
        case .rebased, .syncedOnly:
            leading = []
        }
        // Return opens Merge… on the selected file; with none, ⌘Return runs the main button.
        let opensFile = mode == .table && !selected.isEmpty
        let confirm = opensFile ? "merge…" : facts.mainAction.map(Self.verb)
        view.requiresCommandForDefault = !opensFile
        let hint: [DialogHint] = (confirm.map { [.confirm($0)] } ?? []) + [.close]
        view.setFooter(hint: hint, buttons: [close] + mains, leadingButtons: leading)
    }

    /// What the main button does, as the key hint names it.
    private static func verb(_ action: ConflictsAction) -> String {
        switch action {
        case .commitAndMerge: "commit and merge"
        case .continueRebase: "continue"
        case .continueAndMerge: "continue and merge"
        case .merge: "merge"
        }
    }

    // MARK: - Actions

    /// Return: Merge… on the selected file while files are open, else the main button.
    private func runDefault() {
        if mode == .table, !selected.isEmpty {
            openEditor()
        } else if main.isEnabled, facts.mainAction != nil {
            main.onPress?()
        }
    }

    /// Resolves the selected files with `resolve`, after the question it asks when work no side keeps is lost.
    private func resolve(_ resolve: ConflictsResolve) {
        guard let store, !selected.isEmpty else { return }
        let paths = selected
        Task { [weak self] in
            guard let choice = await store.conflicts.conflictsChoice(resolve, paths: paths) else { return }
            guard let question = choice.question else {
                await store.conflicts.resolveConflicts(choice)
                return
            }
            guard let window = self?.view.window else { return }
            ConflictChoiceQuestion.ask(question, in: window) {
                Task { await store.conflicts.resolveConflicts(choice) }
            }
        }
    }

    private func openEditor() {
        guard let store, selected.count == 1, let path = selected.first, facts.actions(for: selected).merge == true
        else { return }
        Task { await store.conflicts.openMergeEditor(path) }
    }

    /// Abort merge or rebase: the question first when resolutions or replayed commits are lost.
    private func abortStop() {
        guard let store else { return }
        Task { [weak self] in
            guard let question = await store.conflicts.conflictsAbortQuestion() else {
                await store.conflicts.abortConflicts()
                return
            }
            guard let window = self?.view.window else { return }
            OperationAbortQuestion.ask(question.operation, changes: question.changes, in: window) {
                Task { await store.conflicts.abortConflicts() }
            }
        }
    }

    /// Skip commit: the question first when files of the commit were resolved.
    private func skipCommit() {
        guard let store else { return }
        Task { [weak self] in
            guard let question = await store.conflicts.conflictsSkipQuestion() else {
                await store.conflicts.skipConflictsCommit()
                return
            }
            guard let window = self?.view.window else { return }
            OperationSkipQuestion.ask(question.operation, changes: question.changes, in: window) {
                Task { await store.conflicts.skipConflictsCommit() }
            }
        }
    }

    // MARK: - Merge…

    /// Shows Merge… while the store holds a file open in it, and takes it away once it holds none.
    private func followEditor() {
        guard let input = facts.editor else {
            closeEditor()
            applying = nil
            return
        }
        guard editor?.path != input.path, applying != input.path, let window = view.window else { return }
        closeEditor()
        let shown = MergeEditor.show(
            Self.editorInput(input, facts),
            in: window,
            onApply: { [weak self] text in self?.apply(text, path: input.path) },
            onCancel: { [weak self] in
                self?.editor = nil
                self?.store?.conflicts.closeMergeEditor()
            }
        )
        editor = (input.path, shown)
    }

    /// Hands the result to the store; Merge… opens again on the file only if it was not written.
    private func apply(_ text: String, path: String) {
        editor = nil
        applying = path
        Task { [weak self] in
            await self?.store?.conflicts.applyMerge(text)
            self?.applying = nil
            self?.followEditor()
        }
    }

    private func closeEditor() {
        editor?.view.close()
        editor = nil
    }

    private static func editorInput(_ input: MergeFileInput, _ facts: ConflictsFacts) -> MergeEditorInput {
        MergeEditorInput(
            input,
            left: .init(name: facts.workspace.name, role: "workspace"),
            right: .init(name: facts.into.name, role: "target")
        )
    }
}

/// The body of Conflicts: the rebase strip across the top while a rebase waits, the stack under it.
private final class ConflictsBody: FlippedView, DialogBody {
    private var bar: ConflictsRebaseBar?
    private let stack = StackBody()

    init() {
        super.init(frame: .zero)
        addSubview(stack)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func set(bar: ConflictsRebaseBar?, items: [StackBody.Item]) {
        if self.bar !== bar {
            self.bar?.removeFromSuperview()
            if let bar { addSubview(bar) }
            self.bar = bar
        }
        stack.set(items)
        needsLayout = true
    }

    private func barHeight(_ width: CGFloat) -> CGFloat {
        bar?.height(forWidth: width) ?? 0
    }

    var fitsShorterHeight: Bool { stack.fitsShorterHeight }

    func height(forWidth width: CGFloat) -> CGFloat {
        barHeight(width) + stack.height(forWidth: width)
    }

    func shortestHeight(forWidth width: CGFloat) -> CGFloat {
        barHeight(width) + stack.shortestHeight(forWidth: width)
    }

    override func layout() {
        super.layout()
        let top = barHeight(bounds.width)
        bar?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        stack.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    }
}
