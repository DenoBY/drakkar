import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the New workspace form, from `NewWorkspace.dc.html`.
private enum NewWorkspaceMetrics {
    static let dialogWidth: CGFloat = 600
    /// Padding of the form inside the dialog.
    static let inset: CGFloat = 16
    /// Gap between the Agent and Based on columns.
    static let columnGap: CGFloat = 12
    /// Height of a label or hint line.
    static let line: CGFloat = 16
    /// Gap between a label and its field.
    static let labelGap: CGFloat = 6
    /// Gap between the groups of the form.
    static let groupGap: CGFloat = 16
    static let baseLabelWidth: CGFloat = 200
    static let nameLabelWidth: CGFloat = 100
    static let optionalWidth: CGFloat = 60
    /// Error dot of a name that cannot be used, and the text after it.
    static let errorDot: CGFloat = 7
    static let errorDotTop: CGFloat = 5
    static let errorTextOffset: CGFloat = 13
    static let errorLinkGap: CGFloat = 12
    static let folderHintGap: CGFloat = 16
    /// The Advanced toggle: its row, its pull to the left and the summary after it.
    static let advancedHeight: CGFloat = 26
    static let advancedPull: CGFloat = 8
    static let advancedIcon: CGFloat = 10
    static let summaryGap: CGFloat = 2
    static let summaryTop: CGFloat = 5
    /// The open Advanced section: its indent, rows and gaps.
    static let advancedGap: CGFloat = 10
    static let advancedIndent: CGFloat = 16
    static let checkboxHeight: CGFloat = 22
    static let setupNoteHeight: CGFloat = 18
    static let bottom: CGFloat = 4
    static let baseMenuMinWidth: CGFloat = 300
    /// The Based on select.
    static let selectPadding: CGFloat = 10
    static let selectIcon: CGFloat = 13
    static let selectNameX: CGFloat = 31
    static let selectGap: CGFloat = 8
    static let selectChevron: CGFloat = 10
    static let selectReserve: CGFloat = 60
    /// `⎇ worktree-ws-4` under the name.
    static let captionIcon: CGFloat = 12
    static let captionTextX: CGFloat = 18
}

/// The New workspace form (⇧⌘N): agent, base branch, optional name, copied files and setup script.
@MainActor
final class NewWorkspaceDialog {
    private weak var project: ProjectStore?
    private let body: NewWorkspaceBody
    private let dialog: DialogView
    /// The caller does not hold the dialog, yet its buttons and resizing run through it.
    private var openSelf: NewWorkspaceDialog?

    init(project: ProjectStore, suggestedName: String, refs: [BranchRef]) {
        self.project = project
        body = NewWorkspaceBody(project: project, suggestedName: suggestedName, refs: refs)
        let cancel = ChromeButton("Cancel", style: .plain)
        let create = ChromeButton("Create workspace", style: .primary)
        create.toolTip = "Create the worktree and open its tab (⌘↵)"
        let accessory = TextLabel(
            "\(project.project.name) · This Mac",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        dialog = DialogView(
            title: "New workspace",
            accessory: accessory,
            width: NewWorkspaceMetrics.dialogWidth,
            body: body,
            hint: "⌘↵ create · Esc close",
            buttons: [cancel, create]
        )
        dialog.requiresCommandForDefault = true
        cancel.onPress = { [weak self] in self?.close() }
        create.onPress = { [weak self] in self?.create() }
        dialog.onCancel = { [weak self] in self?.close() }
        dialog.onDefault = { [weak self] in self?.create() }
        body.onResize = { [weak self] in self?.dialog.bodyDidResize() }
        body.onSubmit = { [weak self] in self?.create() }
        body.onOpenTaken = { [weak self] workspace in
            self?.close()
            self?.project?.open(workspace)
        }
    }

    func show(in window: NSWindow) {
        openSelf = self
        dialog.show(in: window, focus: body.nameField.field)
    }

    private func close() {
        dialog.close()
        openSelf = nil
    }

    private func create() {
        guard let project, let (agent, request) = body.request() else { return }
        close()
        project.rememberSetupCommand(request.setupCommand)
        Task { await project.newWorkspace(agent: agent, request: request) }
    }
}

/// The fields of the New workspace form.
private final class NewWorkspaceBody: FlippedView, DialogBody, NSTextFieldDelegate {
    var onResize: (() -> Void)?
    var onSubmit: (() -> Void)?
    var onOpenTaken: ((WorkspaceModel) -> Void)?
    let nameField = FieldBox(placeholder: "")

    private weak var project: ProjectStore?
    private let suggestedName: String
    private let refs: [BranchRef]
    private var base: String
    private var agent: AgentKind = .claude
    private var advancedOpen = false

    private let agentLabel = TextLabel("Agent", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let baseLabel = TextLabel("Based on", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let agents = SegmentedControl(
        [
            Segment("claude", glyph: "✻", glyphColor: Theme.Color.accent, hint: "Claude Code starts in the new tab"),
            Segment(
                "shell",
                glyph: "❯",
                glyphColor: Theme.Color.textMuted,
                hint: "Just a shell in the new folder, no agent"
            ),
        ],
        selectedIndex: 0
    )
    private let baseButton = BaseSelect()
    private let baseNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let nameLabel = TextLabel("Name", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let optional = TextLabel("optional", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let branchHint = IconCaption(icon: .branch, color: Theme.Color.statusRemote)
    private let folderHint = IconCaption(icon: .folder, color: Theme.Color.textMuted)
    private let nameNotes = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let takenDot = StatusDotView(.error, diameter: Metrics.dotMedium)
    private let takenText = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError)
    private let openTaken = ChromeButton("Open it", style: .link)
    private let useFree = ChromeButton("", style: .link)
    private let advanced = ChromeButton("Advanced", icon: .chevronRight, style: .plain)
    private let advancedSummary = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let copyFiles: Checkbox
    private let setupLabel = TextLabel("Run setup script", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let setupField: FieldBox
    private let setupNote: TextLabel
    private let copyCandidates: [String]

    init(project: ProjectStore, suggestedName: String, refs: [BranchRef]) {
        self.project = project
        self.suggestedName = suggestedName
        self.refs = refs
        base = project.main.branch ?? "HEAD"
        copyCandidates = project.untrackedCopyCandidates()
        copyFiles = Checkbox(
            "Copy untracked files",
            note: copyCandidates.isEmpty ? "nothing found" : copyCandidates.joined(separator: ", "),
            isOn: !copyCandidates.isEmpty,
            font: DesignTokens.Text.small.nsFont
        )
        setupField = FieldBox(text: project.setupCommand ?? "", placeholder: "uv sync")
        setupNote = TextLabel(
            "Runs in the new folder before the agent starts. Saved for \(project.project.name).",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        super.init(frame: .zero)
        nameField.field.placeholderAttributedString = NSAttributedString(
            string: "\(suggestedName) · auto",
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: Typography.monoRow]
        )
        nameField.field.delegate = self
        advanced.textFont = DesignTokens.Text.small.nsFont
        advanced.iconSize = NewWorkspaceMetrics.advancedIcon
        useFree.textFont = DesignTokens.Text.small.nsFont
        openTaken.textFont = DesignTokens.Text.small.nsFont
        agents.onChange = { [weak self] index in
            self?.agent = index == 0 ? .claude : .shell
            self?.update()
        }
        baseButton.onPress = { [weak self] in self?.showBaseMenu() }
        advanced.onPress = { [weak self] in
            guard let self else { return }
            self.advancedOpen.toggle()
            self.update()
            self.onResize?()
        }
        copyFiles.onChange = { [weak self] _ in self?.update() }
        useFree.onPress = { [weak self] in
            guard let self, let project = self.project else { return }
            self.nameField.field.stringValue = project.freeName(basedOn: self.typedName ?? self.suggestedName)
            self.update()
            self.onResize?()
        }
        openTaken.onPress = { [weak self] in
            guard let self, let name = self.typedName,
                let workspace = self.project?.workspaces.first(where: { $0.folderName == name || $0.name == name })
            else { return }
            self.onOpenTaken?(workspace)
        }
        [
            agentLabel, baseLabel, agents, baseButton, baseNote, nameLabel, optional, nameField, branchHint, folderHint,
            nameNotes, takenDot, takenText, openTaken, useFree, advanced, advancedSummary, copyFiles, setupLabel,
            setupField, setupNote,
        ]
        .forEach(addSubview)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var typedName: String? {
        let text = nameField.field.stringValue.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// What is wrong with the typed name; an empty field means the next `ws-N`.
    private var nameProblem: WorkspaceNameProblem? {
        guard let typedName, let project else { return nil }
        return project.nameProblem(typedName)
    }

    /// The request, or `nil` while the name cannot be used.
    func request() -> (AgentKind, NewWorkspaceRequest)? {
        guard nameProblem == nil else { return nil }
        let setup = setupField.field.stringValue.trimmingCharacters(in: .whitespaces)
        let request = NewWorkspaceRequest(
            name: typedName,
            base: base,
            copiedPaths: copyFiles.isOn ? copyCandidates : [],
            setupCommand: setup.isEmpty ? nil : setup
        )
        return (agent, request)
    }

    private func update() {
        guard let project else { return }
        let ref = refs.first { $0.name == base }
        let isWorkspaceBranch = project.workspaces.contains { $0.branch == base }
        let extra =
            base == project.main.branch
            ? ref.map { String($0.target.prefix(7)) } : (isWorkspaceBranch ? "workspace" : nil)
        baseButton.show(name: base, extra: extra ?? "")
        baseNote.attributedStringValue = baseNoteText(project)

        let shownName = typedName ?? suggestedName
        let prefix = project.app?.settings.branchPrefix ?? "worktree-"
        let folder = project.app?.settings.worktreesFolder ?? ".worktrees"
        branchHint.text = prefix + shownName
        folderHint.text = "\(folder)/\(shownName)"
        nameNotes.stringValue =
            (agent == .claude ? "The tab shows the session’s title once claude names it.\n" : "")
            + "Rename later: the branch follows, the folder stays."
        let problem = nameProblem
        let taken = problem == .taken
        nameField.isInvalid = problem != nil
        [branchHint, folderHint, nameNotes].forEach { $0.isHidden = problem != nil }
        [takenDot, takenText].forEach { $0.isHidden = problem == nil }
        [openTaken, useFree].forEach { $0.isHidden = !taken }
        if let problem, let typedName {
            takenText.stringValue = taken ? "Taken: workspace \(typedName) already exists" : problem.message
            if taken { useFree.title = "Use \(project.freeName(basedOn: typedName))" }
        }
        advanced.icon = advancedOpen ? .chevronDown : .chevronRight
        let copied =
            copyFiles.isOn && !copyCandidates.isEmpty
            ? "copy " + copyCandidates.joined(separator: ", ") : "no files copied"
        let setup = setupField.field.stringValue.isEmpty ? "" : " · setup: " + setupField.field.stringValue
        advancedSummary.stringValue = copied + setup
        advancedSummary.isHidden = advancedOpen
        [copyFiles, setupLabel, setupField, setupNote].forEach { $0.isHidden = !advancedOpen }
        needsLayout = true
    }

    private func baseNoteText(_ project: ProjectStore) -> NSAttributedString {
        let font = DesignTokens.Text.small.nsFont
        let muted: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
        let strong: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.Color.textBody.nsColor]
        let text = NSMutableAttributedString()
        if base == project.main.branch {
            text.append(NSAttributedString(string: "Starts at the last commit of \(base). ", attributes: muted))
            let count = project.uncommittedCount
            if count > 0 {
                text.append(
                    NSAttributedString(
                        string: "Your \(count) uncommitted change\(count == 1 ? " is" : "s are") not copied",
                        attributes: strong
                    )
                )
                text.append(
                    NSAttributedString(
                        string: " — to work on them, open ✻ Claude in your branch from +.",
                        attributes: muted
                    )
                )
            }
        } else if let workspace = project.workspaces.first(where: { $0.branch == base }) {
            text.append(
                NSAttributedString(string: "Starts at the last commit of \(workspace.name). ", attributes: muted)
            )
            text.append(NSAttributedString(string: "Its uncommitted changes are not copied", attributes: strong))
            text.append(NSAttributedString(string: ".", attributes: muted))
        } else if base.contains("/") {
            text.append(NSAttributedString(string: "Starts at \(base) as of the last fetch.", attributes: muted))
        } else {
            text.append(NSAttributedString(string: "Starts at the last commit of \(base).", attributes: muted))
        }
        return text
    }

    private func showBaseMenu() {
        guard let window, let project else { return }
        var entries: [MenuEntry] = []
        let locals = refs.filter { $0.kind == .local }
        let remotes = refs.filter { $0.kind == .remote && !$0.name.hasSuffix("/HEAD") }
        let main = project.main.branch
        let ordered = locals.filter { $0.name == main } + locals.filter { $0.name != main }
        for (index, ref) in (ordered + remotes).enumerated() {
            if index == 1 || (index == ordered.count && !remotes.isEmpty && index > 1) { entries.append(.divider) }
            var item = MenuItem(ref.name, icon: .branch) { [weak self] in
                self?.base = ref.name
                self?.update()
                self?.onResize?()
            }
            item.monoTitle = true
            item.iconColor = Theme.Color.statusRemote
            item.isSelected = ref.name == base
            if ref.name == main {
                item.note = "your tab · " + String(ref.target.prefix(7))
            } else if project.workspaces.contains(where: { $0.branch == ref.name }) {
                item.note = "workspace"
                item.hint = "Committed work of that workspace"
            }
            entries.append(.item(item))
        }
        let menu = PopupMenu(
            entries,
            width: max(NewWorkspaceMetrics.baseMenuMinWidth, baseButton.frame.width),
            searchPlaceholder: "Search branches"
        )
        baseButton.isOpen = true
        let anchor = baseButton.convert(baseButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in self?.baseButton.isOpen = false
        }
    }

    // MARK: - Layout

    func height(forWidth width: CGFloat) -> CGFloat {
        layoutFields(width: width, apply: false)
    }

    override func layout() {
        super.layout()
        _ = layoutFields(width: bounds.width, apply: true)
    }

    /// Lays the fields out top-down; returns the total height.
    private func layoutFields(width: CGFloat, apply: Bool) -> CGFloat {
        typealias Dims = NewWorkspaceMetrics
        let inset = Dims.inset
        let inner = width - inset * 2
        var y = Dims.inset
        func set(_ view: NSView, _ frame: NSRect) {
            if apply { view.frame = frame }
        }
        let agentsWidth = agents.fittingSize.width
        let column = inset + agentsWidth + Dims.columnGap
        set(agentLabel, NSRect(x: inset, y: y, width: agentsWidth, height: Dims.line))
        set(baseLabel, NSRect(x: column, y: y, width: Dims.baseLabelWidth, height: Dims.line))
        y += Dims.line + Dims.labelGap
        set(agents, NSRect(x: inset, y: y, width: agentsWidth, height: DesignTokens.Size.field))
        set(baseButton, NSRect(x: column, y: y, width: width - inset - column, height: DesignTokens.Size.field))
        y += DesignTokens.Size.field + Dims.labelGap
        let noteHeight = baseNote.fittingHeight(width: inner)
        set(baseNote, NSRect(x: inset, y: y, width: inner, height: noteHeight))
        y += noteHeight + Dims.groupGap

        set(nameLabel, NSRect(x: inset, y: y, width: Dims.nameLabelWidth, height: Dims.line))
        set(optional, NSRect(x: width - inset - Dims.optionalWidth, y: y, width: Dims.optionalWidth, height: Dims.line))
        optional.alignment = .right
        y += Dims.line + Dims.labelGap
        set(nameField, NSRect(x: inset, y: y, width: inner, height: DesignTokens.Size.field))
        y += DesignTokens.Size.field + Dims.labelGap
        if nameProblem != nil {
            set(takenDot, NSRect(x: inset, y: y + Dims.errorDotTop, width: Dims.errorDot, height: Dims.errorDot))
            let textX = inset + Dims.errorTextOffset
            let textWidth = takenText.fittingWidth
            set(takenText, NSRect(x: textX, y: y, width: textWidth, height: Dims.line))
            let openWidth = openTaken.intrinsicContentSize.width
            let openX = textX + textWidth + Dims.errorLinkGap
            set(openTaken, NSRect(x: openX, y: y, width: openWidth, height: Dims.line))
            let freeX = openX + openWidth + Dims.errorLinkGap
            set(useFree, NSRect(x: freeX, y: y, width: useFree.intrinsicContentSize.width, height: Dims.line))
            y += Dims.line + Dims.groupGap
        } else {
            let branchWidth = branchHint.fittingWidth
            set(branchHint, NSRect(x: inset, y: y, width: branchWidth, height: Dims.line))
            let folderX = inset + branchWidth + Dims.folderHintGap
            set(folderHint, NSRect(x: folderX, y: y, width: folderHint.fittingWidth, height: Dims.line))
            y += Dims.line + Dims.labelGap
            let notesHeight = nameNotes.fittingHeight(width: inner)
            set(nameNotes, NSRect(x: inset, y: y, width: inner, height: notesHeight))
            y += notesHeight + Dims.groupGap
        }

        let advancedWidth = advanced.intrinsicContentSize.width
        let advancedX = inset - Dims.advancedPull
        set(advanced, NSRect(x: advancedX, y: y, width: advancedWidth, height: Dims.advancedHeight))
        set(
            advancedSummary,
            NSRect(
                x: advancedX + advancedWidth + Dims.summaryGap,
                y: y + Dims.summaryTop,
                width: inner - advancedWidth,
                height: Dims.line
            )
        )
        y += Dims.advancedHeight
        if advancedOpen {
            y += Dims.advancedGap
            let left = inset + Dims.advancedIndent
            let fieldWidth = width - inset - left
            set(copyFiles, NSRect(x: left, y: y, width: fieldWidth, height: Dims.checkboxHeight))
            y += Dims.checkboxHeight + Dims.advancedGap
            set(setupLabel, NSRect(x: left, y: y, width: fieldWidth, height: Dims.line))
            y += Dims.line + Dims.labelGap
            set(setupField, NSRect(x: left, y: y, width: fieldWidth, height: DesignTokens.Size.field))
            y += DesignTokens.Size.field + Dims.labelGap
            set(setupNote, NSRect(x: left, y: y, width: fieldWidth, height: Dims.setupNoteHeight))
            y += Dims.setupNoteHeight
        }
        return y + Dims.bottom
    }

    // MARK: - Name field

    func controlTextDidChange(_ notification: Notification) {
        update()
        onResize?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            onSubmit?()
            return true
        }
        return false
    }
}

/// The Based on select: `⎇ main  a41c9e2  ▾`.
private final class BaseSelect: Surface {
    var onPress: (() -> Void)?
    var isOpen = false {
        didSet { background = isOpen ? Theme.Color.surfaceSelected : Theme.Color.surfaceTerminal }
    }
    private let icon = IconView(.branch, size: NewWorkspaceMetrics.selectIcon, color: Theme.Color.statusRemote)
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let extra = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let chevron = IconView(.chevronDown, size: NewWorkspaceMetrics.selectChevron, color: Theme.Color.textMuted)

    init() {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        [icon, name, extra, chevron].forEach(addSubview)
        showsPointingHand = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(name: String, extra: String) {
        self.name.stringValue = name
        self.extra.stringValue = extra
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = NewWorkspaceMetrics
        let height = bounds.height
        icon.frame = NSRect(
            x: Dims.selectPadding,
            y: (height - Dims.selectIcon) / 2,
            width: Dims.selectIcon,
            height: Dims.selectIcon
        )
        let nameWidth = min(name.fittingWidth, bounds.width - Dims.selectReserve)
        place(name, x: Dims.selectNameX, height: height, width: nameWidth)
        chevron.frame = NSRect(
            x: bounds.width - Dims.selectPadding - Dims.selectChevron,
            y: (height - Dims.selectChevron) / 2,
            width: Dims.selectChevron,
            height: Dims.selectChevron
        )
        let extraX = Dims.selectNameX + nameWidth + Dims.selectGap
        place(extra, x: extraX, height: height, width: max(0, chevron.frame.minX - Dims.selectGap - extraX))
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }
}

/// A mono caption with a small icon: `⎇ worktree-ws-4`.
private final class IconCaption: FlippedView {
    private let icon: IconView
    private let label = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    init(icon: Icon, color: RGBA) {
        self.icon = IconView(icon, size: NewWorkspaceMetrics.captionIcon, color: color)
        super.init(frame: .zero)
        addSubview(self.icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat { NewWorkspaceMetrics.captionTextX + label.fittingWidth }

    override func layout() {
        super.layout()
        typealias Dims = NewWorkspaceMetrics
        icon.frame = NSRect(
            x: 0,
            y: (bounds.height - Dims.captionIcon) / 2,
            width: Dims.captionIcon,
            height: Dims.captionIcon
        )
        place(label, x: Dims.captionTextX, height: bounds.height, width: bounds.width - Dims.captionTextX)
    }
}
