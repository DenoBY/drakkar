import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of Rename branch: the form of New branch.
private enum RenameBranchMetrics {
    static let width = Scale.length(460)
    /// A two-column form: labels 44 wide, 12 to the fields, 10 between rows; `padding: 16px 16px 4px`.
    static let top = Scale.length(16)
    static let bottom = Scale.length(4)
    static let labelWidth = Scale.length(44)
    static let columnGap = Scale.length(12)
    static let rowGap = Scale.length(10)
    static let messageGap = Scale.length(6)
    static let checkboxRow = Scale.length(28)
    /// The explanation sits 2 under the box's row, its text in line with the box's label.
    static let explanationGap = Scale.length(2)
    static let explanationIndent = Metrics.checkboxSize + DesignTokens.Space.s8
}

/// Rename branch…: the new name with its check and, for a branch on origin, Rename on origin too.
///
/// With the box on, Rename deletes the old branch on origin for everyone: only ⌘↵ confirms, as the hint says.
@MainActor
enum RenameBranchDialog {
    /// - Parameters:
    ///   - store: The form's model, loaded.
    ///   - onRename: Runs on Rename, ⌘↵ or ↵ as the box asks, while the store can rename.
    ///   - onCancel: Runs on Cancel and Esc.
    /// - Returns: The form and its name field, which takes focus with the name selected.
    static func make(
        store: BranchRenameStore,
        onRename: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> (dialog: DialogView, focus: NSView) {
        let body = RenameBranchBody(store: store)
        let cancel = ChromeButton("Cancel", style: .plain, onPress: onCancel)
        let rename = ChromeButton("Rename", style: .primary)
        let run = { if store.canRename { onRename() } }
        rename.onPress = run
        let title = store.log.store(of: store.key.project)?.gitTitle("Rename branch") ?? "Rename branch"
        let dialog = DialogView(
            title: title,
            accessory: DialogParts.branch(store.branch),
            width: RenameBranchMetrics.width,
            body: body,
            hint: [.confirm("rename"), .cancel],
            buttons: [cancel, rename]
        )
        dialog.onCancel = onCancel
        dialog.onDefault = run
        body.onCancel = onCancel
        body.onRender = { [weak dialog] in
            rename.isEnabled = store.canRename
            let asksCommand = store.offersOrigin && store.renamesOnOrigin
            if dialog?.requiresCommandForDefault != asksCommand { dialog?.requiresCommandForDefault = asksCommand }
            dialog?.bodyDidResize()
        }
        body.onRender?()
        return (dialog, body.nameField)
    }
}

private final class RenameBranchBody: FlippedView, DialogBody, NSTextFieldDelegate {
    var onRender: (() -> Void)?
    var onCancel: (() -> Void)?
    private let store: BranchRenameStore
    private let nameLabel = TextLabel("Name", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let field: FieldBox
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let problemLine = BranchNameProblemLine()
    private let onOrigin: Checkbox
    private let explanation = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let error = GitErrorView()
    private var shownError: String?
    private var loop: ObservationLoop?

    init(store: BranchRenameStore) {
        self.store = store
        field = FieldBox(text: store.name, placeholder: "branch-name")
        onOrigin = Checkbox("Rename on origin too", isOn: store.renamesOnOrigin, font: DesignTokens.Text.small.nsFont)
        super.init(frame: .zero)
        field.showsFocus = true
        field.field.delegate = self
        onOrigin.onChange = { [weak store] on in store?.renamesOnOrigin = on }
        problemLine.onUseFree = { [weak self] free in self?.take(free) }
        [nameLabel, field, note, problemLine, onOrigin, explanation, error].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var nameField: NSTextField { field.field }

    /// True while the form shows Rename on origin too and its explanation.
    private var showsOrigin: Bool { store.offersOrigin }

    private func render() {
        if field.field.stringValue != store.name { field.field.stringValue = store.name }
        let name = store.newName
        // A refusal counts once the name changes: keeping it renames nothing.
        let refusal = store.isUnchanged ? nil : store.refusal?.sentence
        let sentence = name.isEmpty ? store.problem : refusal
        let failing = store.check.flatMap { $0.problem(for: name) } != nil
        problemLine.show(failing ? store.check : nil, name: name, sentence: sentence)
        field.isInvalid = name.isEmpty || (failing && sentence == nil)
        note.isHidden = !problemLine.isEmpty
        note.attributedStringValue = noteText()
        onOrigin.isHidden = !showsOrigin
        explanation.isHidden = !showsOrigin
        if onOrigin.isOn != store.renamesOnOrigin { onOrigin.isOn = store.renamesOnOrigin }
        explanation.attributedStringValue = explanationText()
        error.show(store.error ?? "", output: store.errorOutput)
        error.isHidden = store.error == nil
        onRender?()
        if store.error != shownError {
            shownError = store.error
            if store.error != nil { enclosingDialog?.reveal(error) }
        }
        needsLayout = true
    }

    /// The grey line of where the branch is, such as "Tracks origin/feature/a.", and why origin's main branch has no
    /// Rename on origin too.
    private func noteText() -> NSAttributedString {
        let small = DesignTokens.Text.small.nsFont
        let muted = Theme.Color.textMuted
        let line = RichText()
        if let workspace = store.workspaceName {
            line.add("Checked out in workspace \(workspace), which keeps its name. ", small, muted)
        }
        if let upstream = store.upstream {
            line.add("Tracks ", small, muted)
                .add(upstream, ReviewType.mono12, Theme.Color.textBody)
                .add(".", small, muted)
            if let main = store.keptMain {
                line.add(" ", small, muted)
                    .add(main, ReviewType.mono12, Theme.Color.textBody)
                    .add(" is the main branch: it stays on origin.", small, muted)
            }
        } else {
            line.add("Not on origin: only the local branch gets the new name.", small, muted)
        }
        return line.value
    }

    /// What Rename on origin too does, or what origin keeps without it.
    private func explanationText() -> NSAttributedString {
        let small = DesignTokens.Text.small.nsFont
        let mono = ReviewType.mono12
        let muted = Theme.Color.textMuted
        let body = Theme.Color.textBody
        let old = store.originBranch ?? store.branch
        let line = RichText()
        guard store.renamesOnOrigin else {
            return line.add("origin keeps ", small, muted).add(old, mono, body)
                .add("; the renamed branch still tracks it.", small, muted).value
        }
        let name = store.newName
        line.add("Pushes ", small, muted)
        if name.isEmpty || store.isUnchanged || store.check == .invalid {
            line.add("the new name", small, muted)
        } else {
            line.add(name, mono, body)
        }
        return line.add(" to origin, deletes ", small, muted).add(old, mono, body)
            .add(
                " there and tracks the new one. The old branch goes for everyone using origin; an open pull request"
                    + " from it closes on GitHub.",
                small,
                muted
            ).value
    }

    /// Puts the free name `Use name-2` offers into the field, the caret after it.
    private func take(_ free: String) {
        store.name = free
        render()
        if let editor = field.field.currentEditor() {
            editor.selectedRange = NSRange(location: (free as NSString).length, length: 0)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        store.name = field.field.stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            // With Rename on origin too only ⌘↵ renames; ↵ does nothing then.
            enclosingDialog?.runDefaultOnReturn()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }

    // MARK: - Layout

    private func fieldWidth(_ width: CGFloat) -> CGFloat {
        width - DesignTokens.Space.s16 * 2 - RenameBranchMetrics.labelWidth - RenameBranchMetrics.columnGap
    }

    private func messageHeight(_ width: CGFloat) -> CGFloat {
        note.isHidden ? problemLine.height(forWidth: width) : note.fittingHeight(width: width)
    }

    private func explanationWidth(_ width: CGFloat) -> CGFloat {
        max(0, width - RenameBranchMetrics.explanationIndent)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = fieldWidth(width)
        var height = RenameBranchMetrics.top + DesignTokens.Size.field + RenameBranchMetrics.messageGap
        height += messageHeight(inner)
        if showsOrigin {
            height += RenameBranchMetrics.rowGap + RenameBranchMetrics.checkboxRow
            height += RenameBranchMetrics.explanationGap + explanation.fittingHeight(width: explanationWidth(inner))
        }
        if store.error != nil { height += RenameBranchMetrics.rowGap + error.height(forWidth: inner) }
        return height + RenameBranchMetrics.bottom
    }

    override func layout() {
        super.layout()
        let left = DesignTokens.Space.s16
        let x = left + RenameBranchMetrics.labelWidth + RenameBranchMetrics.columnGap
        let width = fieldWidth(bounds.width)
        let fieldHeight = DesignTokens.Size.field
        var y = RenameBranchMetrics.top
        place(nameLabel, x: left, top: y, height: fieldHeight, width: RenameBranchMetrics.labelWidth)
        field.frame = NSRect(x: x, y: y, width: width, height: fieldHeight)
        y += fieldHeight + RenameBranchMetrics.messageGap
        let messageHeight = messageHeight(width)
        note.frame = NSRect(x: x, y: y, width: width, height: messageHeight)
        problemLine.frame = NSRect(x: x, y: y, width: width, height: messageHeight)
        y += messageHeight
        if showsOrigin {
            y += RenameBranchMetrics.rowGap
            let size = onOrigin.fittingSize
            onOrigin.frame = NSRect(
                x: x,
                y: y + (RenameBranchMetrics.checkboxRow - size.height) / 2,
                width: size.width,
                height: size.height
            )
            y += RenameBranchMetrics.checkboxRow + RenameBranchMetrics.explanationGap
            let explanationWidth = explanationWidth(width)
            let explanationHeight = explanation.fittingHeight(width: explanationWidth)
            explanation.frame = NSRect(
                x: x + RenameBranchMetrics.explanationIndent,
                y: y,
                width: explanationWidth,
                height: explanationHeight
            )
            y += explanationHeight
        }
        if store.error != nil {
            y += RenameBranchMetrics.rowGap
            error.frame = NSRect(x: x, y: y, width: width, height: error.height(forWidth: width))
        }
    }
}

extension GitFeature {
    /// Opens Rename branch… for a local branch of the window's Git log; after a rename, posts its notice and
    /// reads the log again.
    ///
    /// - Parameters:
    ///   - project: The project whose window shows the form: the Git log's own, or a repository of its folder of
    ///     several.
    ///   - key: The local branch as the window's Git log keys it: by project in a folder of several repositories.
    /// - Returns: The form's model once it is shown, `nil` when it was not shown.
    @discardableResult
    package func showRenameBranch(_ project: ProjectStore, key: BranchKey) async -> BranchRenameStore? {
        // A remote branch has no Rename. Another Git dialog of the window keeps this one from showing.
        guard project.repository.hasRepositories, key.ref.hasPrefix("refs/heads/"),
            !isPresenting(project)
        else { return nil }
        let log = log(of: project)
        let store = BranchRenameStore(log: log, key: key)
        await store.load()
        weak var shown: DialogView?
        let close = { [weak self, weak project] in
            shown?.close()
            if let project { self?.dismissed(project) }
        }
        let (dialog, focus) = RenameBranchDialog.make(
            store: store,
            onRename: { [weak self, weak project] in
                Task {
                    guard let self, let project, let result = await store.rename() else { return }
                    close()
                    self.report(result, for: project)
                    await log.reload()
                }
            },
            onCancel: close
        )
        shown = dialog
        guard present(dialog, for: project, focus: focus) else { return nil }
        return store
    }

    /// Opens Rename branch… for the local branch `ref` of `project`, as its row in the branch menu shows it.
    ///
    /// - Parameters:
    ///   - project: The project the branch is in; a repository of a folder of several is keyed by its name.
    ///   - ref: The local branch.
    /// - Returns: The form's model once it is shown, `nil` when it was not shown.
    @discardableResult
    package func showRenameBranch(_ project: ProjectStore, ref: BranchRef) async -> BranchRenameStore? {
        let log = log(of: project)
        let key = BranchKey(project: log.isMultiRepo ? project.repositoryName : nil, ref: ref.fullName)
        return await showRenameBranch(project, key: key)
    }
}
