import AppKit
import DrakkarCore
import DrakkarState

/// The New workspace form (⇧⌘N): agent, base branch, and the branch `type / name`.
///
/// Setup, teardown and the copied files are the project's Workspace settings; one line here leads there.
@MainActor
final class NewWorkspaceDialog {
    /// Opens the project's Workspace settings, from "Setup, teardown, copy: project Workspace settings…".
    var onOpenWorkspaceSettings: (() -> Void)?
    /// Opens Settings at the branch types, from "Edit types…" in the type menu.
    var onEditBranchTypes: (() -> Void)?
    /// Types the setup request into a new claude tab; the form stays open.
    var onAskClaude: (() -> Void)?

    private weak var project: ProjectStore?
    private let body: NewWorkspaceBody
    private let dialog: DialogView
    private let create = ChromeButton("Create workspace", style: .primary)
    /// The caller does not hold the dialog, yet its buttons and resizing run through it.
    private var openSelf: NewWorkspaceDialog?
    /// Create waits for the branch check; a second ⌘↵ meanwhile does nothing.
    private var isSubmitting = false

    /// Creates the form; `request` fills it again, as Try again… on a rolled back card does.
    init(
        project: ProjectStore,
        suggestedName: String,
        refs: [BranchRef],
        filledWith request: NewWorkspaceRequest? = nil
    ) {
        self.project = project
        body = NewWorkspaceBody(project: project, suggestedName: suggestedName, refs: refs)
        if let request { body.fill(from: request) }
        let cancel = ChromeButton("Cancel", style: .plain)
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
        create.onPress = { [weak self] in self?.submit() }
        dialog.onCancel = { [weak self] in self?.close() }
        dialog.onDefault = { [weak self] in self?.submit() }
        body.onResize = { [weak self] in self?.dialog.bodyDidResize() }
        body.onValidity = { [weak self] canCreate in self?.create.isEnabled = canCreate }
        // The callback is read before close(): closing lets the dialog go, and `self` with it.
        body.onOpenWorkspaceSettings = { [weak self] in
            let open = self?.onOpenWorkspaceSettings
            self?.close()
            open?()
        }
        body.onAskClaude = { [weak self] in self?.onAskClaude?() }
        body.onEditBranchTypes = { [weak self] in
            let open = self?.onEditBranchTypes
            self?.close()
            open?()
        }
    }

    func show(in window: NSWindow) {
        openSelf = self
        dialog.show(in: window, focus: body.nameField.field)
    }

    private func close() {
        body.stopChecking()
        dialog.close()
        openSelf = nil
    }

    private func submit() {
        guard project != nil, !isSubmitting else { return }
        isSubmitting = true
        Task { [weak self] in
            // A branch still being checked is checked first: a taken name keeps the form open with what was typed.
            let request = await self?.body.checkedRequest()
            // Re-check after await: the form may have closed meanwhile.
            guard let self, self.openSelf != nil else { return }
            self.isSubmitting = false
            guard let request, let project = self.project else { return }
            self.close()
            await project.newWorkspace(request)
        }
    }
}

/// The fields of the New workspace form.
private final class NewWorkspaceBody: FlippedView, DialogBody, NSTextFieldDelegate {
    var onResize: (() -> Void)?
    var onValidity: ((Bool) -> Void)?
    var onOpenWorkspaceSettings: (() -> Void)?
    var onEditBranchTypes: (() -> Void)?
    var onAskClaude: (() -> Void)?
    let nameField = FieldBox(placeholder: "")

    private weak var project: ProjectStore?
    /// The next free `ws-N`: the folder, and the branch while no name is typed.
    private let suggestedName: String
    private let refs: [BranchRef]
    private let branchTypes: [String]
    private var base: String
    private var agent: AgentKind = .claude
    private var branchType: String?
    /// The problem of the branch last checked, with what it was checked for.
    private var checked: BranchCheck?
    private var checkTask: Task<Void, Never>?
    /// The next `ws-N` free in this project and the Also in one; `nil` until it is read.
    private var linkName: String?
    private var linkNameTask: Task<Void, Never>?
    private let alsoInRow: AlsoInRow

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
    private let baseButton = FormSelect(icon: .branch, iconColor: Theme.Color.statusRemote)
    private let baseNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let branchLabel = TextLabel("Branch", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let optional = TextLabel("name optional", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let typeButton = FormSelect()
    private let slash = TextLabel("/", font: Typography.monoRow, color: Theme.Color.textMuted)
    private let branchPreview = IconCaption(icon: .branch, color: Theme.Color.statusRemote)
    private let folderPreview = IconCaption(icon: .folder, color: Theme.Color.textMuted)
    /// The Also in project's own branch and folder, under this project's.
    private let otherBranchPreview = IconCaption(icon: .branch, color: Theme.Color.statusRemote)
    private let otherFolderPreview = IconCaption(icon: .folder, color: Theme.Color.textMuted)
    private let branchNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let problemDot = StatusDotView(.error, diameter: NewWorkspaceMetrics.errorDot)
    private let problemText = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError)
    private let useFree = RichLink()
    private let settingsIcon = IconView(.gear, size: NewWorkspaceMetrics.settingsIcon, color: Theme.Color.textMuted)
    private let settingsText = TextLabel(
        "Setup, teardown, copy: project",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private let settingsLink = ChromeButton("Workspace settings…", style: .link)
    private let settingsSource = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// ".env is copied as is" while the project has no setup; see ``SharedDatabaseWarning``.
    private let warningIcon = IconView(
        .warning,
        size: NewWorkspaceMetrics.settingsIcon,
        color: Theme.Color.statusWaiting
    )
    private let warningText = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusWaiting)
    private let warningAsk = ChromeButton("Ask claude to set up", style: .link)
    private let warningHide = ChromeButton("Don't show again for this project", style: .link)
    private var warningLoop: ObservationLoop?
    private var showsWarning = false

    init(project: ProjectStore, suggestedName: String, refs: [BranchRef]) {
        self.project = project
        self.suggestedName = suggestedName
        self.refs = refs
        base = project.main.branch ?? "HEAD"
        let types = project.app?.settings.branchTypes ?? BranchName.defaultTypes
        branchTypes = types
        // The last type chosen for this project, while it is still in the list.
        branchType = project.lastBranchType.flatMap { types.contains($0) ? $0 : nil } ?? types.first
        alsoInRow = AlsoInRow(project: project)
        super.init(frame: .zero)
        nameField.field.placeholderAttributedString = NSAttributedString(
            string: suggestedName,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: Typography.monoRow]
        )
        nameField.field.delegate = self
        settingsLink.textFont = DesignTokens.Text.small.nsFont
        settingsLink.toolTip = "Setup and teardown commands and the files copied into each new workspace"
        settingsLink.onPress = { [weak self] in self?.onOpenWorkspaceSettings?() }
        settingsSource.alignment = .right
        settingsSource.stringValue = Self.sourceText(project.workspaceSettings())
        warningText.attributedStringValue = Self.warningLine
        [warningAsk, warningHide].forEach { $0.textFont = DesignTokens.Text.small.nsFont }
        warningAsk.toolTip = "Opens a claude tab that writes the setup for this project"
        warningHide.toolTip = "Hides this warning for every new workspace of the project"
        warningAsk.onPress = { [weak self] in self?.onAskClaude?() }
        warningHide.onPress = { [weak self] in
            self?.project?.dismissSharedDatabaseWarning()
            self?.refreshWarning()
        }
        agents.onChange = { [weak self] index in
            self?.agent = index == 0 ? .claude : .shell
            self?.update()
        }
        baseButton.onPress = { [weak self] in self?.showBaseMenu() }
        typeButton.onPress = { [weak self] in self?.showTypeMenu() }
        baseButton.setAccessibilityLabel("Based on")
        typeButton.setAccessibilityLabel("Branch type")
        alsoInRow.onChange = { [weak self] in self?.alsoInDidChange() }
        useFree.onPress = { [weak self] in
            guard let self, let suggestion = self.checked?.suggestion else { return }
            self.nameField.field.stringValue = suggestion
            self.nameDidChange()
        }
        [
            agentLabel, baseLabel, agents, baseButton, baseNote, branchLabel, optional, typeButton, slash, nameField,
            branchPreview, folderPreview, otherBranchPreview, otherFolderPreview, branchNote, problemDot, problemText,
            useFree, alsoInRow, settingsIcon, settingsText, settingsLink, settingsSource, warningIcon, warningText,
            warningAsk, warningHide,
        ]
        .forEach(addSubview)
        update()
        // The setup claude writes lands in `.drakkar/workspace.json`: the warning goes when it does.
        warningLoop = ObservationLoop { [weak self] in
            guard let project = self?.project else { return }
            _ = project.workspaceConfigRevision
            self?.refreshWarning()
        }
    }

    private static let warningLine: NSAttributedString = {
        let color = Theme.Color.statusWaiting.nsColor
        let text = NSMutableAttributedString()
        for (part, mono) in [
            (".env", true), (" is copied as is — this workspace will use the same database as main.", false),
        ] {
            let font = mono ? DesignTokens.Text.monoSmall.nsFont : DesignTokens.Text.small.nsFont
            text.append(NSAttributedString(string: part, attributes: [.font: font, .foregroundColor: color]))
        }
        return text
    }()

    /// Shows or hides the shared database warning and the "no setup yet" note, and resizes the form.
    private func refreshWarning() {
        guard let project else { return }
        let shows = project.sharedDatabaseWarning
        settingsSource.stringValue = Self.sourceText(project.workspaceSettings())
        showsWarning = shows
        [warningIcon, warningText, warningAsk, warningHide].forEach { $0.isHidden = !shows }
        needsLayout = true
        onResize?()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// What the branch is made of: the chosen type and the typed name.
    private struct BranchInput: Equatable {
        var type: String?
        var name: String?
        /// The Also in project: the branch must be free there too.
        var alsoIn: URL?
    }

    /// What the last check found for an input; "Use …" offers `suggestion`.
    private struct BranchCheck {
        var input: BranchInput
        var problem: BranchNameProblem?
        var suggestion: String?
    }

    private var typedName: String? {
        let text = nameField.field.stringValue.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    private var input: BranchInput {
        BranchInput(type: branchType, name: typedName, alsoIn: alsoInRow.alsoIn?.projectRoot)
    }

    /// The folder's name: the next `ws-N` free here, or in both projects of a linked workspace.
    private var folderName: String {
        alsoInRow.other == nil ? suggestedName : linkName ?? suggestedName
    }

    /// The problem of the branch in the fields; `nil` while it is being checked or when it can be used.
    private var currentProblem: (problem: BranchNameProblem, suggestion: String?)? {
        guard let checked, checked.input == input, let problem = checked.problem else { return nil }
        return (problem, checked.suggestion)
    }

    /// The request, or `nil` while the branch cannot be used.
    func request() -> NewWorkspaceRequest? {
        guard currentProblem == nil else { return nil }
        return NewWorkspaceRequest(
            branchType: branchType,
            branchName: typedName,
            base: base,
            agent: agent,
            alsoIn: alsoInRow.alsoIn.map { [$0] } ?? []
        )
    }

    /// Fills the fields from a request.
    func fill(from request: NewWorkspaceRequest) {
        agent = request.agent
        agents.selectedIndex = request.agent == .claude ? 0 : 1
        if let requested = request.base { base = requested }
        branchType = request.branchType
        nameField.field.stringValue = request.branchName ?? ""
        alsoInRow.fill(from: request.alsoIn.first)
        update()
        scheduleCheck()
    }

    /// Stops a branch check still waiting; the form is closing.
    func stopChecking() {
        warningLoop?.cancel()
        checkTask?.cancel()
        checkTask = nil
        linkNameTask?.cancel()
        alsoInRow.stop()
    }

    /// Another Also in project or base: the next free `ws-N` and the branch are read again for both.
    private func alsoInDidChange() {
        linkNameTask?.cancel()
        linkName = nil
        if let alsoIn = alsoInRow.alsoIn {
            linkNameTask = Task { [weak self] in
                guard let project = self?.project else { return }
                let name = await project.suggestedLinkName(alsoIn: [alsoIn])
                // Re-check after await: the project may have changed or the form closed.
                guard !Task.isCancelled, let self, self.alsoInRow.alsoIn?.projectRoot == alsoIn.projectRoot else {
                    return
                }
                self.linkName = name
                self.update()
                self.onResize?()
            }
        }
        nameDidChange()
    }

    private func nameDidChange() {
        update()
        onResize?()
        scheduleCheck()
    }

    /// Checks the branch once typing pauses: git is asked for the branch list each time.
    private func scheduleCheck() {
        checkTask?.cancel()
        let input = input
        guard input.name != nil else {
            checked = nil
            return
        }
        checkTask = Task { [weak self] in
            try? await Task.sleep(for: Self.checkDelay)
            guard !Task.isCancelled, let project = self?.project else { return }
            let check = await Self.check(input, in: project)
            // Re-check after await: the fields may have changed or the form closed.
            guard !Task.isCancelled, let self, self.input == input else { return }
            self.show(check)
        }
    }

    /// The request once the branch in the fields is checked, without waiting for typing to pause; `nil`
    /// while it cannot be used, with its problem shown, or when the fields changed meanwhile.
    func checkedRequest() async -> NewWorkspaceRequest? {
        let input = input
        if input.name != nil, checked?.input != input, let project {
            checkTask?.cancel()
            let check = await Self.check(input, in: project)
            // Re-check after await: the fields may have changed or the form closed.
            guard self.input == input, self.project != nil else { return nil }
            show(check)
        }
        return request()
    }

    private static func check(_ input: BranchInput, in project: ProjectStore) async -> BranchCheck {
        let others = input.alsoIn.map { [$0] } ?? []
        let problem = await project.branchNameProblem(type: input.type, name: input.name, alsoIn: others)
        var suggestion: String?
        switch problem {
        case .taken, .takenIn:
            if let name = input.name {
                suggestion = await project.freeBranchName(type: input.type, name: name, alsoIn: others)
            }
        case .noLetters, .invalid, nil:
            break
        }
        return BranchCheck(input: input, problem: problem, suggestion: suggestion)
    }

    private func show(_ check: BranchCheck) {
        checked = check
        update()
        onResize?()
    }

    private static let checkDelay = Duration.milliseconds(250)

    private func update() {
        guard let project else { return }
        let ref = refs.first { $0.name == base }
        let isWorkspaceBranch = project.workspaces.contains { $0.branch == base }
        let extra: String?
        if base == project.main.branch {
            extra = "branch of the main folder"
        } else if project.main.branch == nil, base == "HEAD" {
            // Detached: there is no branch to name, the commit is all there is.
            extra = ref.map { String($0.target.prefix(7)) }
        } else {
            extra = isWorkspaceBranch ? "workspace" : nil
        }
        baseButton.show(name: base, extra: extra ?? "")
        baseNote.attributedStringValue = baseNoteText(project)
        typeButton.show(name: branchType ?? "no type", muted: branchType == nil)

        let branch = typedName.map { BranchName.compose(type: branchType, name: $0) } ?? folderName
        branchPreview.text = branch
        otherBranchPreview.text = branch
        let isLinked = alsoInRow.other != nil
        let folders: [URL]
        if let other = alsoInRow.other {
            folders = project.newLinkFolders(named: folderName, alsoIn: [other.project.root]) ?? []
        } else {
            folders = project.newWorkspaceFolder(named: suggestedName).map { [$0] } ?? []
        }
        func shown(_ url: URL?) -> String {
            url.map { ($0.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath } ?? ""
        }
        folderPreview.text = shown(folders.first)
        otherFolderPreview.text = shown(folders.dropFirst().first)
        branchNote.stringValue = noteText()

        let problem = currentProblem
        nameField.isInvalid = problem != nil
        branchPreview.isHidden = problem != nil
        branchNote.isHidden = problem != nil || isLinked
        folderPreview.isHidden = problem != nil || folders.isEmpty
        otherBranchPreview.isHidden = problem != nil || !isLinked
        otherFolderPreview.isHidden = problem != nil || folders.count < 2
        [problemDot, problemText].forEach { $0.isHidden = problem == nil }
        useFree.isHidden = problem?.suggestion == nil
        if let problem {
            switch problem.problem {
            case .taken(let branch):
                problemText.attributedStringValue = Self.problemText([
                    ("Taken: branch ", false), (branch, true), (" exists", false),
                ])
            case .takenIn(let branch, let repository):
                problemText.attributedStringValue = Self.problemText([
                    ("Taken in \(repository): branch ", false), (branch, true), (" exists", false),
                ])
            case .noLetters, .invalid:
                problemText.attributedStringValue = Self.problemText([(problem.problem.message, false)])
            }
            if let suggestion = problem.suggestion {
                useFree.show([("Use ", false), (BranchName.compose(type: branchType, name: suggestion), true)])
            }
        }
        onValidity?(problem == nil)
        needsLayout = true
    }

    /// The note under the preview: what the folder and the branch are called and when that changes.
    private func noteText() -> String {
        guard let typedName else {
            let later = (branchType.map { "\($0)/" } ?? "") + "<session title>"
            return "No name: the branch is \(folderName) until its first push; "
                + "Push and Create PR offer \(later) and rename it."
        }
        let listed = BranchName.slug(from: typedName)
        return "The folder keeps \(folderName); the workspace is listed as \(listed). "
            + "Rename later: the branch follows, the folder stays."
    }

    private static func problemText(_ parts: [(text: String, mono: Bool)]) -> NSAttributedString {
        let color = Theme.Color.statusError.nsColor
        let text = NSMutableAttributedString()
        for part in parts {
            let font = part.mono ? DesignTokens.Text.monoSmall.nsFont : DesignTokens.Text.small.nsFont
            text.append(NSAttributedString(string: part.text, attributes: [.font: font, .foregroundColor: color]))
        }
        return text
    }

    /// Where setup and teardown are stored, as Stored in of Workspace settings names it, at the right of
    /// the Workspace settings line.
    private static func sourceText(_ settings: WorkspaceSettingsSnapshot) -> String {
        switch settings.source {
        case .repoFile: "Project"
        case .drakkar: settings.setup == nil && settings.teardown == nil ? "no setup yet" : "This Mac"
        }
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

    // MARK: - Menus

    private func showBaseMenu() {
        guard let window, let project else { return }
        let entries = BaseBranchMenu(
            refs: refs,
            mainBranch: project.main.branch,
            mainNote: "main folder",
            workspaceBranches: Set(project.workspaces.compactMap(\.branch))
        ).entries(selected: base) { [weak self] name in
            self?.base = name
            self?.update()
            self?.onResize?()
        }
        let menu = PopupMenu(
            entries,
            width: max(NewWorkspaceMetrics.menuMinWidth, baseButton.frame.width),
            searchPlaceholder: "Search branches"
        )
        baseButton.isOpen = true
        let anchor = baseButton.convert(baseButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in self?.baseButton.isOpen = false
        }
    }

    /// Types from Settings, then "no type", then "Edit types…".
    private func showTypeMenu() {
        guard let window else { return }
        func choice(_ title: String, type: String?) -> MenuItem {
            var item = MenuItem(title) { [weak self] in self?.choose(type: type) }
            item.isSelected = type == branchType
            item.tick = type == branchType
            return item
        }
        var entries: [MenuEntry] = branchTypes.map { .item(choice($0, type: $0)) }
        if !entries.isEmpty { entries.append(.divider) }
        var none = choice("no type", type: nil)
        none.hint = "The branch is just the name"
        entries.append(.item(none))
        entries.append(.divider)
        var edit = MenuItem("Edit types…", icon: .gear) { [weak self] in self?.onEditBranchTypes?() }
        edit.hint = "Settings › Workspaces & Git"
        entries.append(.item(edit))
        let menu = PopupMenu(entries, width: NewWorkspaceMetrics.typeMenuWidth)
        typeButton.isOpen = true
        let anchor = typeButton.convert(typeButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in self?.typeButton.isOpen = false
        }
    }

    private func choose(type: String?) {
        branchType = type
        nameDidChange()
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

        set(branchLabel, NSRect(x: inset, y: y, width: Dims.branchLabelWidth, height: Dims.line))
        set(optional, NSRect(x: width - inset - Dims.optionalWidth, y: y, width: Dims.optionalWidth, height: Dims.line))
        optional.alignment = .right
        y += Dims.line + Dims.labelGap
        set(typeButton, NSRect(x: inset, y: y, width: Dims.typeWidth, height: DesignTokens.Size.field))
        let slashX = inset + Dims.typeWidth + Dims.slashGap
        let slashWidth = slash.fittingWidth
        let slashHeight = slash.fittingSize.height
        set(
            slash,
            NSRect(
                x: slashX,
                y: y + (DesignTokens.Size.field - slashHeight) / 2,
                width: slashWidth,
                height: slashHeight
            )
        )
        let nameX = slashX + slashWidth + Dims.slashGap
        set(nameField, NSRect(x: nameX, y: y, width: width - inset - nameX, height: DesignTokens.Size.field))
        y += DesignTokens.Size.field + Dims.labelGap
        if currentProblem != nil {
            set(problemDot, NSRect(x: inset, y: y + Dims.errorDotTop, width: Dims.errorDot, height: Dims.errorDot))
            let textX = inset + Dims.errorTextOffset
            let textWidth = min(problemText.fittingWidth, inner - Dims.errorTextOffset)
            set(problemText, NSRect(x: textX, y: y, width: textWidth, height: Dims.line))
            let linkX = textX + textWidth + Dims.errorLinkGap
            set(
                useFree,
                NSRect(
                    x: linkX,
                    y: y,
                    width: max(0, min(useFree.fittingWidth, width - inset - linkX)),
                    height: Dims.line
                )
            )
            y += Dims.line + Dims.groupGap
        } else {
            y = layoutPreview(branchPreview, folderPreview, top: y, width: width, apply: apply)
            if !otherBranchPreview.isHidden {
                y += Dims.previewLineGap
                y = layoutPreview(otherBranchPreview, otherFolderPreview, top: y, width: width, apply: apply)
            }
            if branchNote.isHidden {
                y += Dims.groupGap
            } else {
                y += Dims.labelGap
                let notesHeight = branchNote.fittingHeight(width: inner)
                set(branchNote, NSRect(x: inset, y: y, width: inner, height: notesHeight))
                y += notesHeight + Dims.groupGap
            }
        }
        let alsoInHeight = alsoInRow.height(forWidth: width)
        set(alsoInRow, NSRect(x: 0, y: y, width: width, height: alsoInHeight))
        y += alsoInHeight + Dims.groupGap

        let lineHeight = Dims.settingsLine
        let iconTop = (lineHeight - Dims.settingsIcon) / 2
        set(settingsIcon, NSRect(x: inset, y: y + iconTop, width: Dims.settingsIcon, height: Dims.settingsIcon))
        let textX = inset + Dims.settingsIcon + Dims.settingsGap
        let textWidth = settingsText.fittingWidth
        set(settingsText, NSRect(x: textX, y: y, width: textWidth, height: lineHeight))
        let linkX = textX + textWidth + Dims.wordGap
        let linkWidth = settingsLink.intrinsicContentSize.width
        set(settingsLink, NSRect(x: linkX, y: y, width: linkWidth, height: lineHeight))
        let sourceX = linkX + linkWidth + Dims.settingsGap
        set(settingsSource, NSRect(x: sourceX, y: y + 1, width: max(0, width - inset - sourceX), height: Dims.line))
        y += lineHeight
        if showsWarning {
            y += Dims.warningGap
            set(warningIcon, NSRect(x: inset, y: y + 2, width: Dims.settingsIcon, height: Dims.settingsIcon))
            set(warningText, NSRect(x: textX, y: y, width: max(0, width - inset - textX), height: lineHeight))
            y += lineHeight + Dims.previewLineGap
            let askWidth = warningAsk.intrinsicContentSize.width
            set(warningAsk, NSRect(x: textX, y: y, width: askWidth, height: lineHeight))
            let hideX = textX + askWidth + Dims.warningLinkGap
            set(
                warningHide,
                NSRect(x: hideX, y: y, width: warningHide.intrinsicContentSize.width, height: lineHeight)
            )
            y += lineHeight
        }
        return y + Dims.bottom
    }

    /// Lays out the branch and folder preview line from `top`; returns the bottom of the line.
    ///
    /// The folder wraps under the branch, as in a wrapping flex row, when both do not fit.
    private func layoutPreview(
        _ branch: IconCaption,
        _ folder: IconCaption,
        top: CGFloat,
        width: CGFloat,
        apply: Bool
    ) -> CGFloat {
        typealias Dims = NewWorkspaceMetrics
        let inset = Dims.inset
        var y = top
        let branchWidth = min(branch.fittingWidth, width - inset * 2)
        if apply { branch.frame = NSRect(x: inset, y: y, width: branchWidth, height: Dims.line) }
        if !folder.isHidden {
            let folderWidth = folder.fittingWidth
            var folderX = inset + branchWidth + Dims.previewGap
            if folderX + folderWidth > width - inset {
                folderX = inset
                y += Dims.line + Dims.previewLineGap
            }
            if apply {
                folder.frame = NSRect(
                    x: folderX,
                    y: y,
                    width: min(folderWidth, width - inset - folderX),
                    height: Dims.line
                )
            }
        }
        return y + Dims.line
    }

    // MARK: - Name field

    func controlTextDidChange(_ notification: Notification) {
        nameDidChange()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // ↵ alone creates nothing: the dialog creates on ⌘↵, as its hint says.
        selector == #selector(NSResponder.insertNewline(_:))
    }
}
