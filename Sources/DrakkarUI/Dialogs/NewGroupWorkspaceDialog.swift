import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the New workspace form of a folder of several repositories, besides ``NewWorkspaceMetrics``.
private enum GroupFormMetrics {
    /// A project row: `height: 38px; padding: 0 10px; gap: 10px`.
    static let row = Scale.length(38)
    static let rowPadding = Scale.length(10)
    static let rowGap = Scale.length(10)
    /// The checkbox of a row: 14 square, a tick of 11.
    static let box: CGFloat = 14
    static let tick: CGFloat = 11
    static let folderIcon: CGFloat = 14
    /// Between the name and `on main`.
    static let branchGap = Scale.length(8)
    /// The base select of a checked row: `height: 26px; min-width: 120px`.
    static let baseHeight = Scale.length(26)
    static let baseMinWidth = Scale.length(120)
    /// The Folder preview: `padding: 8px 10px`, a 22-point line, the divider `margin: 6px 0`.
    static let previewPadding = Scale.length(8)
    static let previewInset = Scale.length(10)
    static let previewLine = Scale.length(22)
    static let previewIcon: CGFloat = 13
    static let previewGap = Scale.length(8)
    static let previewDivider = Scale.length(6)
}

/// The New workspace form of a folder of several repositories (⌘N, ⇧⌘N): agent, one branch for every
/// project, the projects to check with the base of each, and a preview of the workspace's folder.
@MainActor
final class NewGroupWorkspaceDialog {
    /// Opens the folder's Workspace settings, from "Setup, teardown, copy: each project's own".
    var onOpenWorkspaceSettings: (() -> Void)?
    /// Opens Settings at the branch types, from "Edit types…" in the type menu.
    var onEditBranchTypes: (() -> Void)?

    private weak var project: ProjectStore?
    private let body: GroupWorkspaceBody
    private let dialog: DialogView
    private let create = ChromeButton("Create workspace", style: .primary)
    /// The caller does not hold the dialog, yet its buttons and resizing run through it.
    private var openSelf: NewGroupWorkspaceDialog?
    /// Create waits for the branch check; a second ⌘↵ meanwhile does nothing.
    private var isSubmitting = false

    /// Creates the form on `form`; `request` fills its agent and branch, as Try again… does.
    init(
        project: ProjectStore,
        form: GroupWorkspaceForm,
        suggestedName: String,
        filledWith request: NewWorkspaceRequest? = nil
    ) {
        self.project = project
        body = GroupWorkspaceBody(project: project, form: form, suggestedName: suggestedName)
        if let request { body.fill(from: request) }
        let cancel = ChromeButton("Cancel", style: .plain)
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
        body.onValidity = { [weak self] canCreate in
            self?.create.isEnabled = canCreate
            self?.create.toolTip = canCreate ? nil : "Check a project"
        }
        body.onOpenWorkspaceSettings = { [weak self] in
            let open = self?.onOpenWorkspaceSettings
            self?.close()
            open?()
        }
        body.onEditBranchTypes = { [weak self] in
            let open = self?.onEditBranchTypes
            self?.close()
            open?()
        }
        body.refreshValidity()
    }

    func show(in window: NSWindow) {
        openSelf = self
        dialog.show(in: window, focus: body.nameField.field)
    }

    private func close() {
        body.stop()
        dialog.close()
        openSelf = nil
    }

    private func submit() {
        guard project != nil, !isSubmitting, body.form.canCreate else { return }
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

/// The fields of the New workspace form of a folder of several repositories.
private final class GroupWorkspaceBody: FlippedView, DialogBody, NSTextFieldDelegate {
    var onResize: (() -> Void)?
    var onValidity: ((Bool) -> Void)?
    var onOpenWorkspaceSettings: (() -> Void)?
    var onEditBranchTypes: (() -> Void)?
    let nameField = FieldBox(placeholder: "")
    private(set) var form: GroupWorkspaceForm

    private weak var project: ProjectStore?
    /// The next free `ws-N` of the checked projects: the folder, and the branch while no name is typed.
    private var suggestedName: String
    private var nameTask: Task<Void, Never>?
    private let branchTypes: [String]
    private var agent: AgentKind = .claude
    private var branchType: String?
    /// The problem of the branch last checked, with what it was checked for.
    private var checked: BranchCheck?
    private var checkTask: Task<Void, Never>?

    private let agentLabel = TextLabel("Agent", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let agents = SegmentedControl(
        [
            Segment("claude", glyph: "✻", glyphColor: Theme.Color.accent),
            Segment("shell", glyph: "❯", glyphColor: Theme.Color.textMuted),
        ],
        selectedIndex: 0
    )
    private let branchLabel = TextLabel("Branch", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let branchNote = TextLabel(
        "one name in every project · optional",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private let typeButton = FormSelect()
    private let slash = TextLabel("/", font: Typography.monoRow, color: Theme.Color.textMuted)
    private let noName = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let problemDot = StatusDotView(.error, diameter: NewWorkspaceMetrics.errorDot)
    private let problemText = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError)
    private let useFree = RichLink()

    private let projectsLabel = TextLabel("Projects", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let projectsCount = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let projectsBox = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.sm
    )
    private var projectRows: [GroupProjectRow] = []
    private let projectsHint = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()

    private let folderLabel = TextLabel("Folder", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let folderPath = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let preview = FolderPreview()

    private let settingsIcon = IconView(.gear, size: NewWorkspaceMetrics.settingsIcon, color: Theme.Color.textMuted)
    private let settingsText = TextLabel(
        "Setup, teardown, copy: each project's own",
        style: DesignTokens.Text.small,
        color: Theme.Color.textBody
    )
    private let settingsLink = ChromeButton("Workspace settings…", style: .link)
    private let settingsSource = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init(project: ProjectStore, form: GroupWorkspaceForm, suggestedName: String) {
        self.project = project
        self.form = form
        self.suggestedName = suggestedName
        let types = project.app?.settings.branchTypes ?? BranchName.defaultTypes
        branchTypes = types
        // The last type chosen for this project, while it is still in the list.
        branchType = project.lastBranchType.flatMap { types.contains($0) ? $0 : nil } ?? types.first
        super.init(frame: .zero)
        nameField.field.delegate = self
        branchNote.alignment = .right
        projectsCount.alignment = .right
        folderPath.alignment = .right
        folderPath.lineBreakMode = .byTruncatingHead
        settingsLink.textFont = DesignTokens.Text.small.nsFont
        settingsLink.onPress = { [weak self] in self?.onOpenWorkspaceSettings?() }
        settingsSource.alignment = .right
        agents.onChange = { [weak self] index in
            self?.agent = index == 0 ? .claude : .shell
            self?.update()
        }
        typeButton.onPress = { [weak self] in self?.showTypeMenu() }
        typeButton.setAccessibilityLabel("Branch type")
        useFree.onPress = { [weak self] in
            guard let self, let suggestion = self.checked?.suggestion else { return }
            self.nameField.field.stringValue = suggestion
            self.nameDidChange()
        }
        projectRows = form.projects.enumerated().map { index, formProject in
            let row = GroupProjectRow(formProject, isFirst: index == 0)
            row.onToggle = { [weak self] in self?.toggle(formProject.name) }
            row.onPickBase = { [weak self, weak row] in
                guard let row else { return }
                self?.showBaseMenu(of: formProject, from: row)
            }
            return row
        }
        projectRows.forEach(projectsBox.addSubview)
        [
            agentLabel, agents, branchLabel, branchNote, typeButton, slash, nameField, noName, problemDot, problemText,
            useFree, projectsLabel, projectsCount, projectsBox, projectsHint, folderLabel, folderPath, preview,
            settingsIcon, settingsText, settingsLink, settingsSource,
        ]
        .forEach(addSubview)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - State

    /// What the branch is made of, and the projects it must be free in.
    private struct BranchInput: Equatable {
        var type: String?
        var name: String?
        var roots: [URL]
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
        BranchInput(type: branchType, name: typedName, roots: form.chosen.map(\.path))
    }

    /// The branch every checked project gets.
    private var branch: String {
        typedName.map { BranchName.compose(type: branchType, name: $0) } ?? suggestedName
    }

    private var currentProblem: (problem: BranchNameProblem, suggestion: String?)? {
        guard let checked, checked.input == input, let problem = checked.problem else { return nil }
        return (problem, checked.suggestion)
    }

    /// Fills the agent and the branch from a request; its projects were checked in the form already.
    func fill(from request: NewWorkspaceRequest) {
        agent = request.agent
        agents.selectedIndex = request.agent == .claude ? 0 : 1
        if request.branchName != nil { branchType = request.branchType }
        nameField.field.stringValue = request.branchName ?? ""
        update()
        scheduleCheck()
    }

    /// Stops what still runs; the form is closing.
    func stop() {
        checkTask?.cancel()
        checkTask = nil
        nameTask?.cancel()
    }

    /// Tells the dialog whether Create can run now.
    func refreshValidity() {
        onValidity?(form.canCreate && currentProblem == nil)
    }

    private func toggle(_ name: String) {
        form.toggle(name)
        projectsDidChange()
    }

    /// Other projects: the next free `ws-N` and the branch are read again for them.
    private func projectsDidChange() {
        nameTask?.cancel()
        let request = NewWorkspaceRequest(projects: form.requestProjects)
        nameTask = Task { [weak self] in
            guard let project = self?.project else { return }
            let name = await project.suggestedGroupWorkspaceName(for: request)
            // Re-check after await: the projects may have changed or the form closed.
            guard !Task.isCancelled, let self, self.form.requestProjects == request.projects else { return }
            self.suggestedName = name
            self.update()
            self.onResize?()
        }
        nameDidChange()
    }

    private func nameDidChange() {
        update()
        onResize?()
        scheduleCheck()
    }

    /// Checks the branch once typing pauses: git is asked for the branch list of each checked project.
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

    /// The request once the branch in the fields is checked; `nil` while it cannot be used, with its
    /// problem shown, or when the fields changed meanwhile.
    func checkedRequest() async -> NewWorkspaceRequest? {
        let input = input
        if input.name != nil, checked?.input != input, let project {
            checkTask?.cancel()
            let check = await Self.check(input, in: project)
            // Re-check after await: the fields may have changed or the form closed.
            guard self.input == input, self.project != nil else { return nil }
            show(check)
        }
        guard currentProblem == nil, form.canCreate else { return nil }
        return NewWorkspaceRequest(
            branchType: branchType,
            branchName: typedName,
            agent: agent,
            projects: form.requestProjects
        )
    }

    private static func check(_ input: BranchInput, in project: ProjectStore) async -> BranchCheck {
        let problem = await project.groupBranchNameProblem(type: input.type, name: input.name, in: input.roots)
        var suggestion: String?
        switch problem {
        case .taken, .takenIn:
            if let name = input.name {
                suggestion = await project.freeBranchName(type: input.type, name: name, in: input.roots)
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

    // MARK: - Render

    private func update() {
        nameField.field.placeholderAttributedString = NSAttributedString(
            string: suggestedName,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: Typography.monoRow]
        )
        typeButton.show(name: branchType ?? "no type", muted: branchType == nil)
        let later = (branchType.map { "\($0)/" } ?? "") + "<session title>"
        noName.stringValue =
            "No name: the branch is \(suggestedName) until its first push; "
            + "Push and Create PR offer \(later) and rename it in every project."
        let problem = currentProblem
        nameField.isInvalid = problem != nil
        noName.isHidden = typedName != nil || problem != nil
        [problemDot, problemText].forEach { $0.isHidden = problem == nil }
        useFree.isHidden = problem?.suggestion == nil
        if let problem {
            problemText.attributedStringValue = Self.problemText(problem.problem)
            if let suggestion = problem.suggestion {
                useFree.show([("Use ", false), (BranchName.compose(type: branchType, name: suggestion), true)])
            }
        }
        projectsCount.stringValue = form.countNote
        for row in projectRows {
            guard let formProject = form.projects.first(where: { $0.name == row.name }) else { continue }
            row.show(isChecked: form.isChecked(formProject), base: form.base(of: formProject))
        }
        projectsHint.attributedStringValue = hintText()
        folderPath.stringValue =
            form.folder(named: suggestedName).map {
                ($0.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
            } ?? ""
        preview.show(
            form.preview(branch: branch),
            leftOut: form.leftOut.map(\.name),
            agent: agent,
            root: form.root
        )
        settingsSource.stringValue = form.setupNote
        refreshValidity()
        needsLayout = true
    }

    /// The line under the projects: where their worktrees start and what they leave behind, or why Create is off.
    private func hintText() -> NSAttributedString {
        let font = DesignTokens.Text.small.nsFont
        let muted: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
        let text = NSMutableAttributedString()
        guard form.canCreate else {
            let waiting = Theme.Color.statusWaiting.nsColor
            text.append(
                NSAttributedString(
                    string: "Check at least one project: the agent edits only checked projects.",
                    attributes: [.font: font, .foregroundColor: waiting]
                )
            )
            return text
        }
        text.append(NSAttributedString(string: "Each checked project gets a worktree on ", attributes: muted))
        text.append(
            NSAttributedString(
                string: branch,
                attributes: [.font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: Theme.Color.textBody.nsColor]
            )
        )
        text.append(NSAttributedString(string: " from its base.", attributes: muted))
        if let dirty = form.uncommittedNote {
            text.append(
                NSAttributedString(
                    string: " Uncommitted changes are not copied:",
                    attributes: [.font: font, .foregroundColor: Theme.Color.textBody.nsColor]
                )
            )
            text.append(NSAttributedString(string: " \(dirty).", attributes: muted))
        }
        return text
    }

    private static func problemText(_ problem: BranchNameProblem) -> NSAttributedString {
        let color = Theme.Color.statusError.nsColor
        let parts: [(String, Bool)]
        switch problem {
        case .taken(let branch): parts = [("Taken: branch ", false), (branch, true), (" exists", false)]
        case .takenIn(let branch, let repository):
            parts = [("Taken in \(repository): branch ", false), (branch, true), (" exists", false)]
        case .noLetters, .invalid: parts = [(problem.message, false)]
        }
        let text = NSMutableAttributedString()
        for (part, mono) in parts {
            let font = mono ? DesignTokens.Text.monoSmall.nsFont : DesignTokens.Text.small.nsFont
            text.append(NSAttributedString(string: part, attributes: [.font: font, .foregroundColor: color]))
        }
        return text
    }

    // MARK: - Menus

    /// The branches of `formProject` to start its worktree from, read when the menu opens.
    private func showBaseMenu(of formProject: GroupFormProject, from row: GroupProjectRow) {
        guard let project else { return }
        let store = project.rootRepositories.first { $0.project.path == formProject.path }?.store
        row.baseSelect.isOpen = true
        Task { [weak self, weak row] in
            let refs = await store?.branchRefs() ?? []
            // Re-check after await: the form may have closed or the project been unchecked meanwhile.
            guard let self, let row, let window = self.window, self.form.isChecked(formProject) else {
                row?.baseSelect.isOpen = false
                return
            }
            let entries = BaseBranchMenu(
                refs: refs,
                mainBranch: formProject.branch,
                mainNote: "main folder",
                workspaceBranches: Set(store?.workspaces.compactMap(\.branch) ?? [])
            ).entries(selected: self.form.base(of: formProject)) { [weak self] name in
                self?.form.setBase(name, of: formProject.name)
                self?.update()
            }
            let menu = PopupMenu(entries, width: NewWorkspaceMetrics.menuMinWidth, searchPlaceholder: "Search branches")
            let select = row.baseSelect
            let anchor = select.convert(select.bounds, to: nil)
            menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak select] in select?.isOpen = false }
        }
    }

    /// Types from Settings, then "no type", then "Edit types…".
    private func showTypeMenu() {
        guard let window else { return }
        func choice(_ title: String, type: String?) -> MenuItem {
            var item = MenuItem(title) { [weak self] in
                self?.branchType = type
                self?.nameDidChange()
            }
            item.isSelected = type == branchType
            item.tick = type == branchType
            return item
        }
        var entries: [MenuEntry] = branchTypes.map { .item(choice($0, type: $0)) }
        if !entries.isEmpty { entries.append(.divider) }
        entries.append(.item(choice("no type", type: nil)))
        entries.append(.divider)
        var edit = MenuItem("Edit types…", icon: .gear) { [weak self] in self?.onEditBranchTypes?() }
        edit.hint = "Settings › Workspaces & Git"
        entries.append(.item(edit))
        let menu = PopupMenu(entries, width: NewWorkspaceMetrics.typeMenuWidth)
        typeButton.isOpen = true
        let anchor = typeButton.convert(typeButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in
            self?.typeButton.isOpen = false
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
        // Agent and Branch side by side.
        let agentsWidth = agents.fittingSize.width
        let column = inset + agentsWidth + Dims.columnGap
        let columnWidth = width - inset - column
        set(agentLabel, NSRect(x: inset, y: y, width: agentsWidth, height: Dims.line))
        set(branchLabel, NSRect(x: column, y: y, width: Dims.branchLabelWidth, height: Dims.line))
        let noteWidth = min(branchNote.fittingWidth, columnWidth - Dims.branchLabelWidth)
        set(branchNote, NSRect(x: width - inset - noteWidth, y: y, width: noteWidth, height: Dims.line))
        y += Dims.line + Dims.labelGap
        let field = DesignTokens.Size.field
        set(agents, NSRect(x: inset, y: y, width: agentsWidth, height: field))
        set(typeButton, NSRect(x: column, y: y, width: Dims.typeWidth, height: field))
        let slashX = column + Dims.typeWidth + Dims.slashGap
        let slashWidth = slash.fittingWidth
        let slashHeight = slash.fittingSize.height
        set(slash, NSRect(x: slashX, y: y + (field - slashHeight) / 2, width: slashWidth, height: slashHeight))
        let nameX = slashX + slashWidth + Dims.slashGap
        set(nameField, NSRect(x: nameX, y: y, width: width - inset - nameX, height: field))
        y += field
        if currentProblem != nil {
            y += Dims.labelGap
            set(problemDot, NSRect(x: inset, y: y + Dims.errorDotTop, width: Dims.errorDot, height: Dims.errorDot))
            let textX = inset + Dims.errorTextOffset
            let textWidth = min(problemText.fittingWidth, inner - Dims.errorTextOffset)
            set(problemText, NSRect(x: textX, y: y, width: textWidth, height: Dims.line))
            let linkX = textX + textWidth + Dims.errorLinkGap
            let linkWidth = max(0, min(useFree.fittingWidth, width - inset - linkX))
            set(useFree, NSRect(x: linkX, y: y, width: linkWidth, height: Dims.line))
            y += Dims.line
        } else if !noName.isHidden {
            y += Dims.labelGap
            let height = noName.fittingHeight(width: inner)
            set(noName, NSRect(x: inset, y: y, width: inner, height: height))
            y += height
        }
        y += Dims.groupGap

        // Projects.
        set(projectsLabel, NSRect(x: inset, y: y, width: Dims.branchLabelWidth, height: Dims.line))
        let countWidth = min(projectsCount.fittingWidth, inner - Dims.branchLabelWidth)
        set(projectsCount, NSRect(x: width - inset - countWidth, y: y, width: countWidth, height: Dims.line))
        y += Dims.line + Dims.labelGap
        let rowHeight = GroupFormMetrics.row
        let boxHeight = rowHeight * CGFloat(projectRows.count)
        set(projectsBox, NSRect(x: inset, y: y, width: inner, height: boxHeight))
        if apply {
            for (index, row) in projectRows.enumerated() {
                row.frame = NSRect(x: 0, y: rowHeight * CGFloat(index), width: inner, height: rowHeight)
            }
        }
        y += boxHeight + Dims.labelGap
        let hintHeight = projectsHint.fittingHeight(width: inner)
        set(projectsHint, NSRect(x: inset, y: y, width: inner, height: hintHeight))
        y += hintHeight + Dims.groupGap

        // Folder.
        let folderLabelWidth = folderLabel.fittingWidth
        set(folderLabel, NSRect(x: inset, y: y, width: folderLabelWidth, height: Dims.line))
        let pathX = inset + folderLabelWidth + GroupFormMetrics.previewGap
        set(folderPath, NSRect(x: pathX, y: y, width: max(0, width - inset - pathX), height: Dims.line))
        y += Dims.line + Dims.labelGap
        let previewHeight = preview.height(forWidth: inner)
        set(preview, NSRect(x: inset, y: y, width: inner, height: previewHeight))
        y += previewHeight + Dims.groupGap

        // Setup, teardown, copy.
        let lineHeight = Dims.settingsLine
        let iconTop = (lineHeight - Dims.settingsIcon) / 2
        set(settingsIcon, NSRect(x: inset, y: y + iconTop, width: Dims.settingsIcon, height: Dims.settingsIcon))
        let textX = inset + Dims.settingsIcon + Dims.settingsGap
        let textWidth = settingsText.fittingWidth
        set(settingsText, NSRect(x: textX, y: y, width: textWidth, height: lineHeight))
        let linkX = textX + textWidth + Dims.settingsGap
        let linkWidth = settingsLink.intrinsicContentSize.width
        set(settingsLink, NSRect(x: linkX, y: y, width: linkWidth, height: lineHeight))
        let sourceX = linkX + linkWidth + Dims.settingsGap
        set(settingsSource, NSRect(x: sourceX, y: y + 1, width: max(0, width - inset - sourceX), height: Dims.line))
        y += lineHeight
        return y + Dims.bottom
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

/// A project of the form: its checkbox, `api  on main`, and `from [main ▾]` once checked or `read in place`.
private final class GroupProjectRow: Surface {
    var onToggle: (() -> Void)?
    var onPickBase: (() -> Void)?
    let name: String
    let baseSelect = FormSelect(icon: .branch, iconColor: Theme.Color.statusRemote)
    private let isRoot: Bool
    private var isChecked = false
    private let box = Surface(cornerRadius: DesignTokens.Radius.xs)
    private let tick = IconView(.check, size: GroupFormMetrics.tick, color: Theme.Color.backdrop)
    private let icon = IconView(.folder, size: GroupFormMetrics.folderIcon, color: Theme.Color.textMuted)
    private let title: TextLabel
    private let branch: TextLabel
    private let from = TextLabel("from", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let readInPlace = TextLabel(
        "read in place",
        style: DesignTokens.Text.small,
        color: Theme.Color.textDisabled
    )
    /// Measures the base for the select's width.
    private let baseMeasure = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)

    init(_ project: GroupFormProject, isFirst: Bool) {
        name = project.name
        isRoot = project.isRoot
        title = TextLabel(project.name, font: DesignTokens.Text.bodyStrong.nsFont, color: Theme.Color.textBody)
        branch = TextLabel("on \(project.branch)", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init()
        if !isFirst { dividers = [.top] }
        box.addSubview(tick)
        baseSelect.onPress = { [weak self] in self?.onPickBase?() }
        baseSelect.setAccessibilityLabel("Base of \(project.name)")
        [box, icon, title, branch, from, readInPlace, baseSelect].forEach(addSubview)
        showsPointingHand = !isRoot
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows whether the project is checked and, when it is, the base its worktree starts from.
    func show(isChecked: Bool, base: String) {
        self.isChecked = isChecked
        // The root is always in: its box is ticked and cannot be cleared.
        box.background =
            isChecked ? (isRoot ? Theme.Color.fillDisabled : Theme.Color.accent) : Theme.Color.surfaceTerminal
        box.border = isChecked ? nil : Theme.Color.borderControl
        tick.isHidden = !isChecked
        tick.color = isRoot ? Theme.Color.textMuted : Theme.Color.backdrop
        title.color = isChecked ? Theme.Color.textPrimary : Theme.Color.textBody
        baseSelect.show(name: base)
        baseMeasure.stringValue = base
        [from, baseSelect].forEach { $0.isHidden = !isChecked }
        readInPlace.isHidden = isChecked
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = GroupFormMetrics
        let height = bounds.height
        var x = Dims.rowPadding
        box.frame = NSRect(x: x, y: (height - Dims.box) / 2, width: Dims.box, height: Dims.box)
        tick.frame = NSRect(
            x: (Dims.box - Dims.tick) / 2,
            y: (Dims.box - Dims.tick) / 2,
            width: Dims.tick,
            height: Dims.tick
        )
        x += Dims.box + Dims.rowGap
        icon.frame = NSRect(x: x, y: (height - Dims.folderIcon) / 2, width: Dims.folderIcon, height: Dims.folderIcon)
        x += Dims.folderIcon + Dims.rowGap
        var right = bounds.width - Dims.rowPadding
        if isChecked {
            typealias Form = NewWorkspaceMetrics
            let chrome = Form.selectNameX + Form.selectGap + Form.selectChevron + Form.selectPadding
            let selectWidth = max(Dims.baseMinWidth, baseMeasure.fittingWidth + chrome)
            baseSelect.frame = NSRect(
                x: right - selectWidth,
                y: (height - Dims.baseHeight) / 2,
                width: selectWidth,
                height: Dims.baseHeight
            )
            right -= selectWidth + Dims.rowGap
            let fromWidth = from.fittingWidth
            place(from, x: right - fromWidth, height: height, width: fromWidth)
            right -= fromWidth + Dims.rowGap
        } else {
            let width = readInPlace.fittingWidth
            place(readInPlace, x: right - width, height: height, width: width)
            right -= width + Dims.rowGap
        }
        let titleWidth = min(title.fittingWidth, max(0, right - x))
        place(title, x: x, height: height, width: titleWidth)
        let branchX = x + titleWidth + Dims.branchGap
        place(branch, x: branchX, height: height, width: max(0, min(branch.fittingWidth, right - branchX)))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !isRoot, !(isChecked && baseSelect.frame.contains(point)) else { return }
        onToggle?()
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }

    override func accessibilityLabel() -> String? { name }

    override func accessibilityValue() -> Any? { isChecked }

    override func isAccessibilityEnabled() -> Bool { !isRoot }

    override func accessibilityPerformPress() -> Bool {
        guard !isRoot, let onToggle else { return false }
        onToggle()
        return true
    }
}

/// The Folder preview: a line per checked project's worktree and per link to the root's files, then what
/// stays out of the folder.
private final class FolderPreview: Surface {
    /// The views of one line: icon, `api/`, `worktree · ws-4 from main`.
    private struct Line {
        let icon: IconView
        let name: TextLabel
        let note: TextLabel
    }

    private var lines: [Line] = []
    private let divider = Surface(background: Theme.Color.borderDivider)
    private let outIcon = IconView(.reveal, size: GroupFormMetrics.previewIcon, color: Theme.Color.textMuted)
    private let outText = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private var shown: [GroupFolderLine] = []

    init() {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.sm
        )
        [divider, outIcon, outText].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `preview` and the projects `leftOut`, as the agent `agent` reads them.
    func show(_ preview: [GroupFolderLine], leftOut: [String], agent: AgentKind, root: String) {
        if preview != shown {
            shown = preview
            lines.forEach { line in [line.icon, line.name, line.note].forEach { $0.removeFromSuperview() } }
            lines = preview.map { line in
                let icon =
                    line.kind == .worktree
                    ? IconView(.folder, size: GroupFormMetrics.folderIcon, color: Theme.Color.textMuted)
                    : IconView(.link, size: GroupFormMetrics.previewIcon, color: Theme.Color.textMuted)
                let name = TextLabel(line.name, style: DesignTokens.Text.monoSmall, color: Theme.Color.textPrimary)
                let note = TextLabel(line.note, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
                note.lineBreakMode = .byTruncatingTail
                [icon, name, note].forEach(addSubview)
                return Line(icon: icon, name: name, note: note)
            }
        }
        let hasOut = !leftOut.isEmpty
        [divider, outIcon, outText].forEach { $0.isHidden = !hasOut }
        guard hasOut else { return }
        let font = DesignTokens.Text.small.nsFont
        let muted = Theme.Color.textMuted.nsColor
        let reads = agent == .claude ? "claude reads them in place, read-only" : "open them in \(root)"
        let text = NSMutableAttributedString(
            string: "Not in the folder — \(reads): ",
            attributes: [.font: font, .foregroundColor: muted]
        )
        text.append(
            NSAttributedString(
                string: leftOut.joined(separator: ", "),
                attributes: [.font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: Theme.Color.textBody.nsColor]
            )
        )
        outText.attributedStringValue = text
        needsLayout = true
    }

    private var outTextX: CGFloat {
        GroupFormMetrics.previewInset + GroupFormMetrics.previewIcon + GroupFormMetrics.previewGap
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        typealias Dims = GroupFormMetrics
        var height = Dims.previewPadding * 2 + Dims.previewLine * CGFloat(lines.count)
        if !outText.isHidden {
            height += Dims.previewDivider * 2 + 1
            height += outText.fittingHeight(width: width - outTextX - Dims.previewInset)
        }
        return height
    }

    override func layout() {
        super.layout()
        typealias Dims = GroupFormMetrics
        var y = Dims.previewPadding
        let x = Dims.previewInset
        let right = bounds.width - Dims.previewInset
        for line in lines {
            line.icon.frame = NSRect(
                x: x,
                y: y + (Dims.previewLine - Dims.folderIcon) / 2,
                width: Dims.folderIcon,
                height: Dims.folderIcon
            )
            let nameX = x + Dims.folderIcon + Dims.previewGap
            let nameWidth = min(line.name.fittingWidth, max(0, right - nameX))
            place(line.name, x: nameX, top: y, height: Dims.previewLine, width: nameWidth)
            let noteX = nameX + nameWidth + Dims.previewGap
            place(line.note, x: noteX, top: y, height: Dims.previewLine, width: max(0, right - noteX))
            y += Dims.previewLine
        }
        guard !outText.isHidden else { return }
        y += Dims.previewDivider
        divider.frame = NSRect(x: x, y: y, width: right - x, height: 1)
        y += 1 + Dims.previewDivider
        let textWidth = right - outTextX
        let textHeight = outText.fittingHeight(width: textWidth)
        outIcon.frame = NSRect(
            x: x,
            y: y + (DesignTokens.Text.small.lineHeight - Dims.previewIcon) / 2,
            width: Dims.previewIcon,
            height: Dims.previewIcon
        )
        outText.frame = NSRect(x: outTextX, y: y, width: textWidth, height: textHeight)
    }
}
