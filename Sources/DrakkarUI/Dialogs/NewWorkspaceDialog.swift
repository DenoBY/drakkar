import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Agent switch of the New workspace forms: a segment for each agent, hidden while there is only one.
final class AgentSwitch: SegmentedControl {
    private(set) var kinds: [AgentKind] = []

    convenience init(_ kinds: [AgentKind]) {
        self.init(
            kinds.map { Segment($0.displayName, glyph: $0.mark, glyphColor: $0.markColor) },
            selectedIndex: 0
        )
        self.kinds = kinds
        isHidden = kinds.count < 2
    }

    /// The room it takes before the field beside it, none while hidden.
    var columnWidth: CGFloat { isHidden ? 0 : fittingSize.width + NewWorkspaceMetrics.columnGap }

    /// Shows `kind` as chosen, and the agents the chosen machine cannot run in grey.
    func show(_ kind: AgentKind, on machine: String? = nil, isAble: (AgentKind) -> Bool = { _ in true }) {
        for (index, agent) in kinds.enumerated() {
            let able = isAble(agent)
            setEnabled(able, at: index)
            setHint(able ? nil : "Not on \(machine ?? "this machine")", at: index)
        }
        choice = kinds.firstIndex(of: kind)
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

    private let form: NewWorkspaceForm
    private let body: NewWorkspaceBody
    let dialog: DialogView
    private let create = ChromeButton("Create workspace", style: .primary)
    /// The caller does not hold the dialog, yet its buttons and resizing run through it.
    private var openSelf: NewWorkspaceDialog?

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
        form = NewWorkspaceForm(
            project: project,
            suggestedName: suggestedName,
            refs: refs,
            filledWith: request,
            machines: machines
        )
        body = NewWorkspaceBody(form, project: project)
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
        create.isEnabled = form.canCreate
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
        body.stop()
        dialog.close()
        openSelf = nil
    }

    private func submit() {
        Task { [weak self] in
            guard let request = await self?.form.submit(), let self else { return }
            self.close()
            await self.form.create(request)
        }
    }
}

/// The fields of the New workspace form.
private final class NewWorkspaceBody: FlippedView, DialogBody, NSTextFieldDelegate, NewWorkspaceFormDelegate {
    var onResize: (() -> Void)?
    var onValidity: ((Bool) -> Void)?
    var onOpenWorkspaceSettings: (() -> Void)?
    var onEditBranchTypes: (() -> Void)?
    var onAskAgent: (() -> Void)?
    let nameField = FieldBox(placeholder: "")

    private let form: NewWorkspaceForm
    private weak var project: ProjectStore?
    private let machineLabel = TextLabel("Machine", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let machineButton = FormSelect(icon: .mac, iconColor: Theme.Color.textBody, font: Typography.row)
    private lazy var elsewhere = BaseElsewhereBox(
        onPush: { [weak self] in self?.form.pushBase() },
        onUseOrigin: { [weak self] in
            self?.form.useOriginBase()
            self?.formDidChange()
        }
    )
    private let agentLabel = TextLabel("Agent", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let baseLabel = TextLabel("Based on", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let agents: AgentSwitch
    private let baseButton = FormSelect(icon: .branch, iconColor: Theme.Color.statusRemote)
    private let baseNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let branchLabel = TextLabel("Branch", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let optional = TextLabel("name optional", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let typeButton = FormSelect()
    private let slash = TextLabel("/", font: Typography.monoRow, color: Theme.Color.textMuted)
    private let preview = WorkspacePreviewLine()
    private let branchNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private lazy var problem = BranchProblemLine { [weak self] in
        guard let self else { return }
        self.form.useFreeName()
        self.nameField.field.stringValue = self.form.name
        self.formDidChange()
    }
    private lazy var settingsLine = WorkspaceSettingsLine(
        onOpen: { [weak self] in self?.onOpenWorkspaceSettings?() },
        onAskAgent: { [weak self] in self?.onAskAgent?() },
        onHideWarning: { [weak self] in
            self?.form.dismissSharedDatabaseWarning()
            self?.settingsDidChange()
        }
    )
    private var settingsLoop: ObservationLoop?

    init(_ form: NewWorkspaceForm, project: ProjectStore) {
        self.form = form
        self.project = project
        agents = AgentSwitch(form.agents)
        super.init(frame: .zero)
        form.delegate = self
        nameField.field.placeholderAttributedString = NSAttributedString(
            string: form.suggestedName,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: Typography.monoRow]
        )
        nameField.field.stringValue = form.name
        nameField.field.delegate = self
        agentLabel.isHidden = agents.isHidden
        agents.onChange = { [weak self] index in
            guard let self else { return }
            self.form.choose(agent: self.agents.kinds[index])
        }
        baseButton.onPress = { [weak self] in self?.showBaseMenu() }
        machineButton.onPress = { [weak self] in self?.showMachineMenu() }
        typeButton.onPress = { [weak self] in self?.showTypeMenu() }
        machineButton.setAccessibilityLabel("Machine")
        baseButton.setAccessibilityLabel("Based on")
        typeButton.setAccessibilityLabel("Branch type")
        let showsMachines = form.machines?.showsRow == true
        [machineLabel, machineButton].forEach { $0.isHidden = !showsMachines }
        optional.alignment = .right
        [
            machineLabel, machineButton, elsewhere, agentLabel, baseLabel, agents, baseButton, baseNote, branchLabel,
            optional, typeButton, slash, nameField, preview, branchNote, problem, settingsLine,
        ]
        .forEach(addSubview)
        update()
        // The setup the agent writes lands in `.drakkar/workspace/workspace.json`: the warning goes when it does.
        settingsLoop = ObservationLoop { [weak self] in self?.settingsDidChange() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func stop() {
        settingsLoop?.cancel()
        form.stop()
    }

    func branchWasChecked() { formDidChange() }

    private func formDidChange() {
        update()
        onResize?()
    }

    private func showSettingsLine() {
        settingsLine.show(
            owner: form.server?.machine.name ?? "project",
            source: form.setupSource,
            warns: form.warnsOfSharedDatabase,
            agent: project?.mainAgent ?? DrakkarCore.Settings().mainAgent
        )
    }

    private func settingsDidChange() {
        showSettingsLine()
        needsLayout = true
        onResize?()
    }

    private func update() {
        if let current = form.machines?.current {
            machineButton.show(icon: current.machine.icon)
            machineButton.show(name: current.machine.name, extra: current.path)
        }
        agents.show(form.agent, on: form.machines?.current?.machine.name, isAble: form.isAble)
        baseButton.show(name: form.base, extra: form.baseDetail)
        baseNote.attributedStringValue = Self.text(form.baseNote)
        elsewhere.show(form.baseElsewhere, base: form.base)
        baseNote.isHidden = !elsewhere.isHidden
        typeButton.show(name: form.branchType ?? "no type", muted: form.branchType == nil)
        let found = form.problem
        nameField.isInvalid = found != nil
        problem.show(found, freeBranch: form.freeBranch)
        preview.show(branch: form.branch, folder: form.folder)
        branchNote.stringValue = form.branchNote
        [preview, branchNote].forEach { $0.isHidden = found != nil }
        showSettingsLine()
        onValidity?(form.canCreate)
        needsLayout = true
    }

    private static func text(_ runs: [NewWorkspaceForm.Run]) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for run in runs {
            let color = run.isStrong ? Theme.Color.textBody : Theme.Color.textMuted
            text.append(
                NSAttributedString(
                    string: run.text,
                    attributes: [.font: DesignTokens.Text.small.nsFont, .foregroundColor: color.nsColor]
                )
            )
        }
        return text.drawingAgentMarks()
    }

    // MARK: - Menus

    private func showMachineMenu() {
        guard let window, let machines = form.machines else { return }
        var entries: [MenuEntry] = machines.places.map { place in
            var item = MenuItem(place.machine.name, icon: place.machine.icon) { [weak self] in
                machines.select(place.machine.name)
                self?.formDidChange()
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
        machineButton.show(PopupMenu(entries, width: machineButton.frame.width), in: window)
    }

    private func showBaseMenu() {
        guard let window else { return }
        let entries = BaseBranchMenu(
            refs: form.refs,
            mainBranch: form.mainBranch,
            mainNote: "main folder",
            workspaceBranches: form.workspaceBranches
        ).entries(selected: form.base) { [weak self] name in
            self?.form.base = name
            self?.formDidChange()
        }
        let menu = PopupMenu(
            entries,
            width: max(NewWorkspaceMetrics.menuMinWidth, baseButton.frame.width),
            searchPlaceholder: "Search branches"
        )
        baseButton.show(menu, in: window)
    }

    private func showTypeMenu() {
        typeButton.showBranchTypeMenu(
            types: form.branchTypes,
            selected: form.branchType,
            onChoose: { [weak self] type in
                self?.form.choose(branchType: type)
                self?.formDidChange()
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
        let field = DesignTokens.Size.field
        var y = Dims.inset
        func set(_ view: NSView, _ frame: NSRect) {
            if apply { view.frame = frame }
        }
        if !machineButton.isHidden {
            set(
                machineLabel,
                NSRect(x: inset, y: y + (field - Dims.line) / 2, width: Dims.machineLabelWidth, height: Dims.line)
            )
            let buttonX = inset + Dims.machineLabelWidth
            set(machineButton, NSRect(x: buttonX, y: y, width: width - inset - buttonX, height: field))
            y += field + Dims.groupGap - Dims.labelGap
        }
        let agentsWidth = agents.fittingSize.width
        let column = inset + agents.columnWidth
        set(agentLabel, NSRect(x: inset, y: y, width: agentsWidth, height: Dims.line))
        set(baseLabel, NSRect(x: column, y: y, width: Dims.baseLabelWidth, height: Dims.line))
        y += Dims.line + Dims.labelGap
        set(agents, NSRect(x: inset, y: y, width: agentsWidth, height: field))
        set(baseButton, NSRect(x: column, y: y, width: width - inset - column, height: field))
        y += field + Dims.labelGap
        let baseHeight =
            elsewhere.isHidden ? baseNote.fittingHeight(width: inner) : elsewhere.height(forWidth: inner)
        set(elsewhere.isHidden ? baseNote : elsewhere, NSRect(x: inset, y: y, width: inner, height: baseHeight))
        y += baseHeight + Dims.groupGap

        set(branchLabel, NSRect(x: inset, y: y, width: Dims.branchLabelWidth, height: Dims.line))
        set(optional, NSRect(x: width - inset - Dims.optionalWidth, y: y, width: Dims.optionalWidth, height: Dims.line))
        y += Dims.line + Dims.labelGap
        set(typeButton, NSRect(x: inset, y: y, width: Dims.typeWidth, height: field))
        let slashX = inset + Dims.typeWidth + Dims.slashGap
        let slashWidth = slash.fittingWidth
        let slashHeight = slash.fittingSize.height
        set(slash, NSRect(x: slashX, y: y + (field - slashHeight) / 2, width: slashWidth, height: slashHeight))
        let nameX = slashX + slashWidth + Dims.slashGap
        set(nameField, NSRect(x: nameX, y: y, width: width - inset - nameX, height: field))
        y += field + Dims.labelGap
        if problem.isHidden {
            let previewHeight = preview.height(forWidth: inner)
            set(preview, NSRect(x: inset, y: y, width: inner, height: previewHeight))
            y += previewHeight + Dims.labelGap
            let noteHeight = branchNote.fittingHeight(width: inner)
            set(branchNote, NSRect(x: inset, y: y, width: inner, height: noteHeight))
            y += noteHeight + Dims.groupGap
        } else {
            set(problem, NSRect(x: inset, y: y, width: inner, height: Dims.line))
            y += Dims.line + Dims.groupGap
        }
        let settingsHeight = settingsLine.height
        set(settingsLine, NSRect(x: inset, y: y, width: inner, height: settingsHeight))
        return y + settingsHeight + Dims.bottom
    }

    // MARK: - Name field

    func controlTextDidChange(_ notification: Notification) {
        form.type(name: nameField.field.stringValue)
        formDidChange()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        enclosingDialog?.runDefaultOnReturn()
        return true
    }
}
