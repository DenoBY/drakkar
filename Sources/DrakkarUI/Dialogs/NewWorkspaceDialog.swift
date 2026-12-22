import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Agent switch of the New workspace forms: a segment for each agent, then shell.
enum AgentSwitch {
    /// What the segments start, in their order.
    static let kinds = AgentKind.agents + [.shell]

    /// A switch with the default agent chosen.
    static func make() -> SegmentedControl {
        SegmentedControl(
            kinds.map { Segment($0.name, glyph: $0.mark, glyphColor: $0.markColor) },
            selectedIndex: index(of: .defaultAgent)
        )
    }

    /// The segment of `kind`.
    static func index(of kind: AgentKind) -> Int {
        kinds.firstIndex(of: kind) ?? 0
    }
}

/// The New workspace form (⇧⌘N): agent, base branch, and the branch `type / name`.
///
/// Setup, teardown and the copied files are the project's Workspace settings; one line here leads there.
@MainActor
final class NewWorkspaceDialog {
    /// Opens the project's Workspace settings, from "Setup, teardown, copy: project Workspace settings…".
    var onOpenWorkspaceSettings: (() -> Void)?
    /// Opens Settings at the branch types, from "Edit types…" in the type menu.
    var onEditBranchTypes: (() -> Void)?
    /// Types the setup request into a new agent tab; the form stays open.
    var onAskAgent: (() -> Void)?

    private weak var project: (any NewWorkspaceProject)?
    private let body: NewWorkspaceBody
    private let machines: NewWorkspaceMachines?
    let dialog: DialogView
    private let create = ChromeButton("Create workspace", style: .primary)
    /// The caller does not hold the dialog, yet its buttons and resizing run through it.
    private var openSelf: NewWorkspaceDialog?
    /// Create waits for the branch check; a second ↵ meanwhile does nothing.
    private var isSubmitting = false

    /// Creates the form; `request` fills it again, as Try again… on a rolled back card does.
    ///
    /// `machines` are where the project lives; with two or more the form starts with the Machine row.
    init(
        project: ProjectStore,
        suggestedName: String,
        refs: [BranchRef],
        filledWith request: NewWorkspaceRequest? = nil,
        machines: NewWorkspaceMachines? = nil
    ) {
        self.project = project
        self.machines = machines
        body = NewWorkspaceBody(project: project, suggestedName: suggestedName, refs: refs, machines: machines)
        if let request { body.fill(from: request) }
        let cancel = ChromeButton("Cancel", style: .plain)
        let accessory = TextLabel(
            machines?.subtitle ?? "\(project.project.name) · This Mac",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        dialog = DialogView(
            title: "New workspace",
            accessory: accessory,
            width: NewWorkspaceMetrics.dialogWidth,
            body: body,
            hint: [.confirm("create"), .cancel],
            buttons: [cancel, create]
        )
        cancel.onPress = { [weak self] in self?.close() }
        create.onPress = { [weak self] in self?.submit() }
        dialog.onCancel = { [weak self] in self?.close() }
        dialog.onDefault = { [weak self] in self?.submit() }
        body.onResize = { [weak self] in self?.dialog.bodyDidResize() }
        body.onValidity = { [weak self] canCreate in self?.create.isEnabled = canCreate }
        // The fields filled above told their validity before anyone listened.
        create.isEnabled = body.canCreate
        // The callback is read before close(): closing lets the dialog go, and `self` with it.
        body.onOpenWorkspaceSettings = { [weak self] in
            let open = self?.onOpenWorkspaceSettings
            self?.close()
            open?()
        }
        body.onAskAgent = { [weak self] in self?.onAskAgent?() }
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
            // With a Machine row the chosen machine makes it, whichever place the form opened on.
            if let machines = self.machines, machines.showsRow {
                machines.perform(.create(request, on: machines.selected))
            } else {
                await project.creations.newWorkspace(request)
            }
        }
    }
}

/// The fields of the New workspace form.
private final class NewWorkspaceBody: FlippedView, DialogBody, NSTextFieldDelegate {
    var onResize: (() -> Void)?
    var onValidity: ((Bool) -> Void)?
    var onOpenWorkspaceSettings: (() -> Void)?
    var onEditBranchTypes: (() -> Void)?
    var onAskAgent: (() -> Void)?
    let nameField = FieldBox(placeholder: "")

    private weak var project: ProjectStore?
    /// The machines where the project lives; `nil` for this Mac alone.
    private let machines: NewWorkspaceMachines?
    /// The next free `ws-N`: the folder, and the branch while no name is typed.
    private let suggestedName: String
    private let refs: [BranchRef]
    private let branchTypes: [String]
    private var base: String
    private var agent: AgentKind = .defaultAgent
    private var branchType: String?
    private lazy var branchCheck = BranchCheck<BranchInput>(
        project: project,
        input: { [weak self] in self?.input },
        onFound: { [weak self] in
            self?.update()
            self?.onResize?()
        }
    )

    private let machineLabel = TextLabel("Machine", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let machineButton = FormSelect(icon: .mac, iconColor: Theme.Color.textBody, font: Typography.row)
    /// The base branch is only on another machine: what to do, with Push and Use origin/….
    private let elsewhere = Surface(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.md)
    private let elsewhereTitle = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let elsewhereText = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let pushLink = ChromeButton("", style: .link)
    private let originLink = ChromeButton("", style: .link)
    private let agentLabel = TextLabel("Agent", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let baseLabel = TextLabel("Based on", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let agents = AgentSwitch.make()
    private let baseButton = FormSelect(icon: .branch, iconColor: Theme.Color.statusRemote)
    private let baseNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let branchLabel = TextLabel("Branch", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let optional = TextLabel("name optional", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let typeButton = FormSelect()
    private let slash = TextLabel("/", font: Typography.monoRow, color: Theme.Color.textMuted)
    private let branchPreview = IconCaption(icon: .branch, color: Theme.Color.statusRemote)
    private let folderPreview = IconCaption(icon: .folder, color: Theme.Color.textMuted)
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
    private let warningAsk = ChromeButton("Ask \(AgentKind.defaultAgent.name) to set up", style: .link)
    private let warningHide = ChromeButton("Don't show again for this project", style: .link)
    private var warningLoop: ObservationLoop?
    private var showsWarning = false

    init(project: ProjectStore, suggestedName: String, refs: [BranchRef], machines: NewWorkspaceMachines?) {
        self.project = project
        self.machines = machines
        self.suggestedName = suggestedName
        self.refs = refs
        base = project.main.branch ?? "HEAD"
        let types = project.windowApp?.settings.branchTypes ?? BranchName.defaultTypes
        branchTypes = types
        // The last type chosen for this project, while it is still in the list.
        branchType = project.creations.lastBranchType.flatMap { types.contains($0) ? $0 : nil } ?? types.first
        super.init(frame: .zero)
        nameField.field.placeholderAttributedString = NSAttributedString(
            string: suggestedName,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: Typography.monoRow]
        )
        nameField.field.delegate = self
        settingsLink.textFont = DesignTokens.Text.small.nsFont
        settingsLink.onPress = { [weak self] in self?.onOpenWorkspaceSettings?() }
        settingsSource.alignment = .right
        settingsSource.stringValue = sourceLine(project)
        warningText.attributedStringValue = Self.warningLine
        [warningAsk, warningHide].forEach { $0.textFont = DesignTokens.Text.small.nsFont }
        warningAsk.onPress = { [weak self] in self?.onAskAgent?() }
        warningHide.onPress = { [weak self] in
            self?.project?.setups.dismissSharedDatabaseWarning()
            self?.refreshWarning()
        }
        agents.onChange = { [weak self] index in
            self?.agent = AgentSwitch.kinds[index]
            self?.update()
        }
        baseButton.onPress = { [weak self] in self?.showBaseMenu() }
        machineButton.onPress = { [weak self] in self?.showMachineMenu() }
        machineButton.setAccessibilityLabel("Machine")
        [pushLink, originLink].forEach { $0.textFont = DesignTokens.Text.small.nsFont }
        pushLink.onPress = { [weak self] in
            guard let self, let machines = self.machines, let from = machines.onlyElsewhere(self.base) else { return }
            machines.perform(.push(branch: self.base, from: from))
        }
        originLink.onPress = { [weak self] in
            guard let self, let ref = self.machines?.originRef(of: self.base) else { return }
            self.base = ref
            self.update()
            self.onResize?()
        }
        [elsewhereTitle, elsewhereText, pushLink, originLink].forEach(elsewhere.addSubview)
        let showsMachines = machines?.showsRow == true
        [machineLabel, machineButton].forEach { $0.isHidden = !showsMachines }
        [machineLabel, machineButton, elsewhere].forEach(addSubview)
        typeButton.onPress = { [weak self] in self?.showTypeMenu() }
        baseButton.setAccessibilityLabel("Based on")
        typeButton.setAccessibilityLabel("Branch type")
        useFree.onPress = { [weak self] in
            guard let self, let suggestion = self.branchCheck.suggestion else { return }
            self.nameField.field.stringValue = suggestion
            self.nameDidChange()
        }
        [
            agentLabel, baseLabel, agents, baseButton, baseNote, branchLabel, optional, typeButton, slash, nameField,
            branchPreview, folderPreview, branchNote, problemDot, problemText, useFree, settingsIcon, settingsText,
            settingsLink, settingsSource, warningIcon, warningText, warningAsk, warningHide,
        ]
        .forEach(addSubview)
        update()
        // The setup the agent writes lands in `.drakkar/workspace/workspace.json`: the warning goes when it does.
        warningLoop = ObservationLoop { [weak self] in
            guard let project = self?.project else { return }
            _ = project.settings.revision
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
        let shows = project.settings.sharedDatabaseWarning
        settingsSource.stringValue = sourceLine(project)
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
    private struct BranchInput: BranchCheckInput, Equatable {
        var type: String?
        var name: String?

        func problem(in project: any NewWorkspaceProject) async -> BranchNameProblem? {
            await project.creations.branchNameProblem(type: type, name: name)
        }

        func freeName(_ name: String, in project: any NewWorkspaceProject) async -> String? {
            await project.creations.freeBranchName(type: type, name: name)
        }
    }

    private var input: BranchInput {
        BranchInput(type: branchType, name: nameField.typedName)
    }

    /// The request, or `nil` while the branch cannot be used.
    func request() -> NewWorkspaceRequest? {
        guard canCreate else { return nil }
        return NewWorkspaceRequest(
            branchType: branchType,
            branchName: nameField.typedName,
            base: base,
            agent: agent
        )
    }

    /// Fills the fields from a request.
    func fill(from request: NewWorkspaceRequest) {
        agent = request.agent
        agents.selectedIndex = AgentSwitch.index(of: request.agent)
        if let requested = request.base { base = requested }
        branchType = request.branchType
        nameField.field.stringValue = request.branchName ?? ""
        update()
        branchCheck.schedule()
    }

    /// Stops a branch check still waiting; the form is closing.
    func stopChecking() {
        warningLoop?.cancel()
        branchCheck.stop()
    }

    private func nameDidChange() {
        update()
        onResize?()
        branchCheck.schedule()
    }

    /// The request once the branch in the fields is checked, without waiting for typing to pause; `nil`
    /// while it cannot be used, with its problem shown, or when the fields changed meanwhile.
    func checkedRequest() async -> NewWorkspaceRequest? {
        guard await branchCheck.checkNow() else { return nil }
        return request()
    }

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
        updateMachine()
        typeButton.show(name: branchType ?? "no type", muted: branchType == nil)

        let branch = nameField.typedName.map { BranchName.compose(type: branchType, name: $0) } ?? suggestedName
        branchPreview.text = branch
        let folder = project.creations.newWorkspaceFolder(named: suggestedName)
        folderPreview.text =
            serverPlace.map { "\($0.workspacesFolder)/\(suggestedName)" }
            ?? folder.map(project.shownPath) ?? ""
        branchNote.stringValue = noteText()

        let problem = branchCheck.problem
        nameField.isInvalid = problem != nil
        branchPreview.isHidden = problem != nil
        branchNote.isHidden = problem != nil
        folderPreview.isHidden = problem != nil || folder == nil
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
        onValidity?(canCreate)
        needsLayout = true
    }

    /// Whether Create can run: the branch can be used, and the chosen machine has the base.
    var canCreate: Bool { branchCheck.problem == nil && elsewhere.isHidden }

    /// The chosen machine when it is a server: the form shows its folders, branches and setup.
    private var serverPlace: NewWorkspacePlace? {
        guard let current = machines?.current, current.machine.kind == .server else { return nil }
        return current
    }

    /// The Machine row, the setup line of the chosen machine, and the box of a base branch it lacks.
    private func updateMachine() {
        guard let machines, let current = machines.current else {
            elsewhere.isHidden = true
            return
        }
        machineButton.show(icon: current.machine.icon)
        machineButton.show(name: current.machine.name, extra: current.path)
        settingsText.stringValue = "Setup, teardown, copy: \(serverPlace?.machine.name ?? "project")"
        if let project { settingsSource.stringValue = sourceLine(project) }
        guard let other = machines.onlyElsewhere(base) else {
            elsewhere.isHidden = true
            baseNote.isHidden = false
            return
        }
        elsewhere.isHidden = false
        baseNote.isHidden = true
        let name = current.machine.name
        elsewhereTitle.stringValue = "\(base) is only on \(other)"
        elsewhereText.stringValue =
            "\(name) gets code through git only. Push the branch from \(other), then \(name) fetches it."
        pushLink.title = "Push \(base) on \(other)…"
        let origin = machines.originRef(of: base)
        originLink.title = "Use origin/\(base)"
        originLink.isEnabled = origin != nil
    }

    private func showMachineMenu() {
        guard let window, let machines else { return }
        var entries: [MenuEntry] = machines.places.map { place in
            var item = MenuItem(place.machine.name, icon: place.machine.icon) { [weak self] in
                machines.select(place.machine.name)
                self?.update()
                self?.onResize?()
            }
            item.tick = place.machine.name == machines.selected
            item.isCurrent = place.machine.name == machines.selected
            item.iconColor = place.machine.health.isReachable ? Theme.Color.textMuted : Theme.Color.textFaint
            item.isEnabled = place.machine.health.isReachable
            item.note = place.machine.health.isReachable ? place.path : place.machine.health.word
            return .item(item)
        }
        entries.append(.divider)
        for server in machines.addable {
            var item = MenuItem("Add \(machines.project) to \(server)…") { machines.perform(.addTo(server)) }
            item.tick = false
            entries.append(.item(item))
        }
        var connect = MenuItem("Connect a server…") { machines.perform(.connectServer) }
        connect.tick = false
        entries.append(.item(connect))
        let menu = PopupMenu(entries, width: machineButton.frame.width)
        machineButton.isOpen = true
        let anchor = machineButton.convert(machineButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in
            self?.machineButton.isOpen = false
        }
    }

    /// The note under the preview: what the folder and the branch are called and when that changes.
    private func noteText() -> String {
        guard let typedName = nameField.typedName else {
            let later = (branchType.map { "\($0)/" } ?? "") + "<session title>"
            return "No name: the branch is \(suggestedName) until its first push; "
                + "Push offers \(later) and renames it."
        }
        let listed = BranchName.slug(from: typedName)
        return "The folder keeps \(suggestedName); the workspace is listed as \(listed). "
            + "Rename later changes only that name; the branch and folder stay."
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

    /// The right of the Workspace settings line: the setup of the chosen server, else where setup is stored.
    private func sourceLine(_ project: ProjectStore) -> String {
        guard let server = serverPlace else { return Self.sourceText(project.settings.snapshot()) }
        return server.setup.map { "\($0) · on \(server.machine.name)" } ?? "no setup yet"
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
        if base == project.main.branch, let server = serverPlace {
            let note = server.mainNote.map { " \($0)" } ?? ""
            text.append(
                NSAttributedString(
                    string: "Starts at the last commit of \(base) on \(server.machine.name)\(note).",
                    attributes: muted
                )
            )
        } else if base == project.main.branch {
            text.append(NSAttributedString(string: "Starts at the last commit of \(base). ", attributes: muted))
            let count = project.gitState.uncommittedCount
            if count > 0 {
                let opener = "\(AgentKind.defaultAgent.mark) \(AgentKind.defaultAgent.name.capitalized)"
                text.append(
                    NSAttributedString(
                        string: "Your \(plural(count, "uncommitted change")) \(count == 1 ? "is" : "are") not copied",
                        attributes: strong
                    )
                )
                text.append(
                    NSAttributedString(
                        string: " — to work on them, open \(opener) in your branch from +.",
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
        return text.drawingAgentMarks()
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

    private func showTypeMenu() {
        typeButton.showBranchTypeMenu(
            types: branchTypes,
            selected: branchType,
            onChoose: { [weak self] type in
                self?.branchType = type
                self?.nameDidChange()
            },
            onEditTypes: { [weak self] in self?.onEditBranchTypes?() }
        )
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
        if !machineButton.isHidden {
            let field = DesignTokens.Size.field
            set(
                machineLabel,
                NSRect(x: inset, y: y + (field - Dims.line) / 2, width: Dims.machineLabelWidth, height: Dims.line)
            )
            let buttonX = inset + Dims.machineLabelWidth
            set(machineButton, NSRect(x: buttonX, y: y, width: width - inset - buttonX, height: field))
            y += field + Dims.groupGap - Dims.labelGap
        }
        let agentsWidth = agents.fittingSize.width
        let column = inset + agentsWidth + Dims.columnGap
        set(agentLabel, NSRect(x: inset, y: y, width: agentsWidth, height: Dims.line))
        set(baseLabel, NSRect(x: column, y: y, width: Dims.baseLabelWidth, height: Dims.line))
        y += Dims.line + Dims.labelGap
        set(agents, NSRect(x: inset, y: y, width: agentsWidth, height: DesignTokens.Size.field))
        set(baseButton, NSRect(x: column, y: y, width: width - inset - column, height: DesignTokens.Size.field))
        y += DesignTokens.Size.field + Dims.labelGap
        if elsewhere.isHidden {
            let noteHeight = baseNote.fittingHeight(width: inner)
            set(baseNote, NSRect(x: inset, y: y, width: inner, height: noteHeight))
            y += noteHeight + Dims.groupGap
        } else {
            let height = layoutElsewhere(width: inner, apply: apply)
            set(elsewhere, NSRect(x: inset, y: y, width: inner, height: height))
            y += height + Dims.groupGap
        }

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
        if branchCheck.problem != nil {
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
            if branchNote.isHidden {
                y += Dims.groupGap
            } else {
                y += Dims.labelGap
                let notesHeight = branchNote.fittingHeight(width: inner)
                set(branchNote, NSRect(x: inset, y: y, width: inner, height: notesHeight))
                y += notesHeight + Dims.groupGap
            }
        }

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
            set(
                warningIcon,
                NSRect(x: inset, y: y + DesignTokens.Space.s2, width: Dims.settingsIcon, height: Dims.settingsIcon)
            )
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

    /// Lays out the box of a base branch only on another machine; returns its height.
    private func layoutElsewhere(width: CGFloat, apply: Bool) -> CGFloat {
        typealias Dims = NewWorkspaceMetrics
        let padding = Dims.elsewherePadding
        let inner = width - padding * 2
        var y = padding
        let titleHeight = DesignTokens.Text.bodyStrong.lineHeight
        if apply { elsewhereTitle.frame = NSRect(x: padding, y: y, width: inner, height: titleHeight) }
        y += titleHeight + Dims.elsewhereGap
        let textHeight = elsewhereText.fittingHeight(width: inner)
        if apply { elsewhereText.frame = NSRect(x: padding, y: y, width: inner, height: textHeight) }
        y += textHeight + Dims.elsewhereGap
        let pushWidth = pushLink.intrinsicContentSize.width
        if apply {
            pushLink.frame = NSRect(x: padding, y: y, width: pushWidth, height: Dims.settingsLine)
            originLink.frame = NSRect(
                x: padding + pushWidth + Dims.elsewhereLinkGap,
                y: y,
                width: originLink.intrinsicContentSize.width,
                height: Dims.settingsLine
            )
        }
        return y + Dims.settingsLine + padding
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
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        enclosingDialog?.runDefaultOnReturn()
        return true
    }
}
