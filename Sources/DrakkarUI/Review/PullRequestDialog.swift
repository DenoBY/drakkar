import AppKit
import DrakkarCore
import DrakkarState

/// Create pull request: pushes the workspace branch, then opens the pull request through `gh`.
///
/// A `ws-N` branch gets its one name here and on origin first, `type/slug` of the session title, and
/// is renamed before the push; a branch with a name is pushed as it is.
@MainActor
final class PullRequestDialog {
    let view: DialogView
    private let facts: PullRequestFacts
    private weak var store: ReviewStore?
    private let form: PullRequestForm
    private let create = FilledButton("Create PR", fill: Theme.Color.accent)
    private var loop: ObservationLoop?

    init(_ facts: PullRequestFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        form = PullRequestForm(facts, store: store)
        let accessory = TextLabel(
            "for workspace \(facts.workspace.name)",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        view = DialogView(
            title: "Create pull request",
            accessory: accessory,
            width: ReviewMetrics.pullRequestWidth,
            body: form,
            hint: "uses gh" + (facts.repository.map { " · \($0)" } ?? ""),
            buttons: [DialogParts.cancel { store.closeDialog() }, create]
        )
        create.onPress = { [weak self] in self?.submit() }
        view.onDefault = { [weak self] in self?.submit() }
        view.onCancel = { store.closeDialog() }
        view.requiresCommandForDefault = true
        form.onResize = { [weak self] in self?.view.bodyDidResize() }
        form.onPickBase = { [weak self] anchor in self?.pickBase(anchor) }
        form.onDraft = { [weak self] in self?.render() }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    /// Focus for the first field once the dialog is shown: the name of a `ws-N` branch, else the title.
    var firstField: NSView { form.nameField?.field ?? form.titleField.field }

    private func render() {
        guard let store else { return }
        form.show(github: store.github)
        updateButton()
        create.isEnabled = store.github == .ready && !store.isRunning && form.nameProblem == nil
    }

    private func updateButton() {
        create.title = form.isDraft ? "Create draft PR" : "Create PR"
        view.needsLayout = true
    }

    private func pickBase(_ anchor: NSView) {
        guard let window = anchor.window else { return }
        var entries: [MenuEntry] = []
        for remote in [false, true] {
            let bases = facts.bases.filter { $0.isRemote == remote }
            guard !bases.isEmpty else { continue }
            entries.append(.header(remote ? "REMOTE" : "LOCAL"))
            for base in bases {
                var item = MenuItem(base.name, icon: .branch) { [weak self] in self?.form.base = base.name }
                item.iconColor = Theme.Color.statusRemote
                item.monoTitle = true
                item.note = base.isDefault ? "default" : nil
                item.key = base.name == form.base ? "✓" : nil
                item.isSelected = base.name == form.base
                item.indent = DesignTokens.Space.s8
                entries.append(.item(item))
            }
        }
        let menu = PopupMenu(entries, width: ReviewMetrics.basePickerWidth, searchPlaceholder: "Search branches")
        form.basePicker.isOn = true
        menu.show(in: window, anchor: anchor.convert(anchor.bounds, to: nil), placement: .belowLeading) { [weak self] in
            self?.form.basePicker.isOn = false
        }
    }

    private func submit() {
        guard let store, store.github == .ready, !store.isRunning, form.nameProblem == nil else { return }
        let remote = form.branchName
        let title = form.title
        let body = form.body
        let base = form.base
        let draft = form.isDraft
        create.isEnabled = false
        Task {
            await store.createPullRequest(remoteBranch: remote, title: title, body: body, base: base, isDraft: draft)
        }
    }
}

/// The fields of the pull request dialog in a label column grid.
private final class PullRequestForm: FlippedView, DialogBody {
    var onResize: (() -> Void)?
    var onPickBase: ((NSView) -> Void)?
    var onDraft: (() -> Void)?
    let titleField: FieldBox
    /// The name of a `ws-N` branch before its first push; `nil` for a branch that has a name.
    let nameField: BranchNameField?
    let basePicker = ChromeButton("", icon: .branch, style: .secondary)
    var base: String {
        didSet { updateBase() }
    }
    private let facts: PullRequestFacts
    private let labels = ["Branch", "Name", "Title", "Description"].map {
        TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    }
    private let branch: InlineRow
    private let arrow = TextLabel("→", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    /// `Pushed as feature/x — one name here and on origin.` under the branch of a named, unpushed branch.
    private let pushedAs = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    /// What the other worktrees of a linked workspace keep that the pull request leaves out, in yellow
    /// under the branch; `nil` when none.
    private let linkedWarning: TextLabel?
    private let descriptionView = NSTextView()
    private let descriptionScroll = ChromeScrollView()
    private let descriptionBox = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.sm
    )
    private let draft = Checkbox("Draft", isOn: false, font: DesignTokens.Text.small.nsFont)
    private let errorDot = StatusDotView(.error, diameter: Metrics.dotMedium)
    private let error = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
    private var github = GitHubState.checking

    init(_ facts: PullRequestFacts, store: ReviewStore) {
        self.facts = facts
        base = facts.defaultBase
        branch = DialogParts.branch(facts.localBranch)
        nameField = facts.proposal.map { proposal in
            BranchNameField(
                type: proposal.type,
                name: proposal.name,
                current: proposal.current,
                types: store.project?.app?.settings.branchTypes ?? BranchName.defaultTypes,
                note: .pullRequest(sessionTitle: proposal.sessionTitle),
                noteGap: DesignTokens.Space.s4,
                workspace: facts.workspace,
                store: store
            )
        }
        titleField = FieldBox(text: facts.title, font: DesignTokens.Text.body.nsFont)
        linkedWarning = facts.linkedWarning.map { DialogParts.note($0, color: Theme.Color.statusWaiting) }
        super.init(frame: .zero)
        basePicker.textFont = Typography.monoRow
        basePicker.textColor = Theme.Color.textPrimary
        basePicker.toolTip = "Base branch of the PR"
        basePicker.onPress = { [weak self] in
            guard let self else { return }
            self.onPickBase?(self.basePicker)
        }
        let mono = ReviewType.mono12
        let small = DesignTokens.Text.small.nsFont
        pushedAs.attributedStringValue =
            RichText()
            .add("Pushed as ", small, Theme.Color.textMuted)
            .add(facts.remoteBranch, mono, Theme.Color.textBody)
            .add(" — one name here and on origin.", small, Theme.Color.textMuted)
            .value
        pushedAs.isHidden = facts.isPushed || nameField != nil
        labels[1].isHidden = nameField == nil
        descriptionView.string = facts.body
        descriptionView.font = DesignTokens.Text.code.nsFont
        descriptionView.textColor = Theme.Color.textPrimary.nsColor
        descriptionView.insertionPointColor = Theme.Color.textPrimary.nsColor
        descriptionView.drawsBackground = false
        descriptionView.isRichText = false
        descriptionView.allowsUndo = true
        descriptionView.textContainerInset = NSSize(width: 0, height: 0)
        descriptionView.textContainer?.lineFragmentPadding = 0
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = ReviewMetrics.editorLineHeight
        paragraph.maximumLineHeight = ReviewMetrics.editorLineHeight
        descriptionView.defaultParagraphStyle = paragraph
        descriptionView.typingAttributes[.paragraphStyle] = paragraph
        descriptionView.textStorage?.addAttribute(
            .paragraphStyle,
            value: paragraph,
            range: NSRange(location: 0, length: (facts.body as NSString).length)
        )
        descriptionView.setAccessibilityLabel("Description")
        descriptionView.isVerticallyResizable = true
        descriptionView.autoresizingMask = [.width]
        descriptionView.textContainer?.widthTracksTextView = true
        descriptionScroll.drawsBackground = false
        descriptionScroll.hasVerticalScroller = true
        descriptionScroll.autohidesScrollers = true
        descriptionScroll.documentView = descriptionView
        descriptionBox.addSubview(descriptionScroll)
        draft.toolTip = "Reviewers are not asked until you mark it ready on GitHub"
        draft.onChange = { [weak self] _ in self?.onDraft?() }
        labels.forEach(addSubview)
        [branch, arrow, basePicker, pushedAs, titleField, descriptionBox, draft, errorDot, error]
            .forEach(addSubview)
        if let linkedWarning { addSubview(linkedWarning) }
        if let nameField {
            addSubview(nameField)
            nameField.onChange = { [weak self] in
                self?.onResize?()
                self?.onDraft?()
            }
        }
        updateBase()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The branch's one name here and on origin.
    var branchName: String { nameField?.branch ?? facts.remoteBranch }
    /// Why the typed name cannot be used, `nil` when it can or the branch has a name.
    var nameProblem: String? { nameField?.problem }
    var title: String { titleField.field.stringValue }
    var body: String { descriptionView.string }
    var isDraft: Bool { draft.isOn }

    func show(github: GitHubState) {
        guard github != self.github else { return }
        self.github = github
        let mono = ReviewType.mono12
        let small = DesignTokens.Text.small.nsFont
        let text = RichText()
        // Commands to type sit on a chip.
        let code = { (command: String) in
            text.value.append(
                NSAttributedString(
                    string: "\u{2009}\(command)\u{2009}",
                    attributes: [
                        .font: mono, .foregroundColor: Theme.Color.textPrimary.nsColor,
                        .backgroundColor: Theme.Color.surfaceSelected.nsColor,
                    ]
                )
            )
        }
        switch github {
        case .notInstalled:
            text.add("GitHub CLI is not installed. Run ", small, Theme.Color.textBody)
            code("brew install gh")
            text.add(", then ", small, Theme.Color.textBody)
            code("gh auth login")
            text.add(" in a shell tab, then try again.", small, Theme.Color.textBody)
        case .signedOut:
            text.add("GitHub CLI is not signed in. Run ", small, Theme.Color.textBody)
            code("gh auth login")
            text.add(" in a shell tab, then try again. Not installed: ", small, Theme.Color.textBody)
            code("brew install gh")
        case .failed(let reason):
            text.add("GitHub CLI did not answer: \(reason). Close this and try again.", small, Theme.Color.textBody)
        case .checking, .ready:
            break
        }
        error.attributedStringValue = text.value
        let failed = github != .checking && github != .ready
        error.isHidden = !failed
        errorDot.isHidden = !failed
        onResize?()
        needsLayout = true
    }

    private func updateBase() {
        basePicker.title = base
        needsLayout = true
    }

    // MARK: - Layout

    private var insets: NSEdgeInsets { ReviewMetrics.formInsets }

    private var hasError: Bool { !error.isHidden }

    private func errorHeight(width: CGFloat) -> CGFloat {
        guard hasError else { return 0 }
        let textWidth = width - insets.left - insets.right - Metrics.dotMedium - DesignTokens.Space.s8
        return DesignTokens.Space.s6 + max(error.fittingHeight(width: textWidth), DesignTokens.Text.small.lineHeight)
    }

    private func fieldWidth(in width: CGFloat) -> CGFloat {
        width - insets.left - ReviewMetrics.formLabelWidth - DesignTokens.Space.s12 - insets.right
    }

    /// The Name row, or the "Pushed as" line under the branch; zero for a pushed branch.
    private func nameHeight(width: CGFloat) -> CGFloat {
        let gap = ReviewMetrics.formRowGap
        if let nameField { return nameField.height(forWidth: fieldWidth(in: width)) + gap }
        return pushedAs.isHidden ? 0 : DesignTokens.Space.s4 + DesignTokens.Text.small.lineHeight
    }

    /// The linked warning under the branch, with the row gap after it; zero without one.
    private func warningHeight(width: CGFloat) -> CGFloat {
        guard let linkedWarning else { return 0 }
        return linkedWarning.fittingHeight(width: fieldWidth(in: width)) + ReviewMetrics.formRowGap
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let gap = ReviewMetrics.formRowGap
        let rows =
            ReviewMetrics.remoteFieldHeight + gap + nameHeight(width: width) + warningHeight(width: width)
            + ReviewMetrics.formFieldHeight + gap
            + ReviewMetrics.descriptionHeight + gap + ReviewMetrics.checkboxRow
        return insets.top + rows + insets.bottom + errorHeight(width: width)
    }

    override func layout() {
        super.layout()
        let gap = ReviewMetrics.formRowGap
        let labelX = insets.left
        let fieldX = labelX + ReviewMetrics.formLabelWidth + DesignTokens.Space.s12
        let fieldWidth = bounds.width - fieldX - insets.right
        var y = insets.top
        // Branch
        let rowHeight = ReviewMetrics.remoteFieldHeight
        place(labels[0], x: labelX, top: y, height: rowHeight, width: ReviewMetrics.formLabelWidth)
        let branchWidth = branch.fittingSize.width
        place(branch, x: fieldX, top: y, height: rowHeight, width: branchWidth)
        var x = fieldX + branchWidth + DesignTokens.Space.s8
        place(arrow, x: x, top: y, height: rowHeight, width: arrow.fittingWidth)
        x += arrow.fittingWidth + DesignTokens.Space.s8
        let pickerWidth = basePicker.intrinsicContentSize.width
        basePicker.frame = NSRect(x: x, y: y, width: pickerWidth, height: rowHeight)
        if !pushedAs.isHidden {
            y += rowHeight + DesignTokens.Space.s4
            place(pushedAs, x: fieldX, top: y, height: DesignTokens.Text.small.lineHeight, width: fieldWidth)
            y += DesignTokens.Text.small.lineHeight + gap
        } else {
            y += rowHeight + gap
        }
        if let linkedWarning {
            let height = linkedWarning.fittingHeight(width: fieldWidth)
            linkedWarning.frame = NSRect(x: fieldX, y: y, width: fieldWidth, height: height)
            y += height + gap
        }
        // Name
        if let nameField {
            place(labels[1], x: labelX, top: y, height: rowHeight, width: ReviewMetrics.formLabelWidth)
            let height = nameField.height(forWidth: fieldWidth)
            nameField.frame = NSRect(x: fieldX, y: y, width: fieldWidth, height: height)
            y += height + gap
        }
        // Title
        let fieldHeight = ReviewMetrics.formFieldHeight
        place(labels[2], x: labelX, top: y, height: fieldHeight, width: ReviewMetrics.formLabelWidth)
        titleField.frame = NSRect(x: fieldX, y: y, width: fieldWidth, height: fieldHeight)
        y += fieldHeight + gap
        // Description
        labels[3].frame = NSRect(
            x: labelX,
            y: y + DesignTokens.Space.s6,
            width: ReviewMetrics.formLabelWidth,
            height: DesignTokens.Text.small.lineHeight
        )
        let descriptionHeight = ReviewMetrics.descriptionHeight
        descriptionBox.frame = NSRect(x: fieldX, y: y, width: fieldWidth, height: descriptionHeight)
        descriptionScroll.frame = NSRect(
            x: DesignTokens.Space.s10,
            y: DesignTokens.Space.s8,
            width: fieldWidth - DesignTokens.Space.s10 * 2,
            height: descriptionHeight - DesignTokens.Space.s8 * 2
        )
        descriptionView.frame.size.width = descriptionScroll.contentSize.width
        y += descriptionHeight + gap
        draft.frame = NSRect(x: fieldX, y: y, width: draft.fittingSize.width, height: ReviewMetrics.checkboxRow)
        y += ReviewMetrics.checkboxRow
        if hasError {
            y += DesignTokens.Space.s6
            let dot = Metrics.dotMedium
            errorDot.frame = NSRect(
                x: insets.left,
                y: y + (DesignTokens.Text.small.lineHeight - dot) / 2,
                width: dot,
                height: dot
            )
            let textX = insets.left + dot + DesignTokens.Space.s8
            let textWidth = bounds.width - textX - insets.right
            error.frame = NSRect(x: textX, y: y, width: textWidth, height: error.fittingHeight(width: textWidth))
        }
    }
}
