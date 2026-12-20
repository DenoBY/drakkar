import AppKit
import DrakkarCore
import DrakkarState

/// How a copy shows as a review target: its name, the second line of its row, status dot and counts,
/// the same as its row in the Workspaces sidebar.
struct ReviewTargetLook: Equatable {
    var name: String
    var note: String
    var dot: DotStyle
    var noteColor: RGBA
    var additions: Int
    var deletions: Int

    init(_ workspace: WorkspaceModel, in project: ProjectStore) {
        if workspace.isMain {
            let status = project.mainStatus
            name = project.mainName
            note = project.mainNote
            dot = project.mainTabs.isEmpty ? .idle : status.dotStyle
            noteColor = status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted
        } else {
            let status = project.status(of: workspace)
            name = workspace.name
            note = project.note(for: workspace)
            dot = project.tabState.tab(for: workspace) == nil ? .idle : status.dotStyle
            if workspace.isMerged, status == .done { dot = .done }
            noteColor = status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted
        }
        additions = workspace.isMerged ? 0 : workspace.additions
        deletions = workspace.isMerged ? 0 : workspace.deletions
    }

    /// Takes the counts of the changes the review read, untracked files left out as CHANGED FILES counts
    /// them, so the chip and the header agree; the sidebar's counts stay while they are read, when they
    /// measure the same comparison.
    ///
    /// The chip counts the whole copy, whatever project the header shows.
    mutating func useCounts(of store: ReviewStore) {
        let keepsListCounts = store.targetFiles.isEmpty && store.isLoading && store.showsWorkspaceListCounts
        guard !store.isTargetMerged, !keepsListCounts else { return }
        let groups = store.targetGroups
        additions = groups.additions
        deletions = groups.deletions
    }

    /// `+56 −8`, or `±0` without changes, in the colours of added and removed lines.
    func counts(font: NSFont) -> NSAttributedString {
        Self.counts(additions, deletions, font: font)
    }

    /// `+38 −6`, or `±0` without changes, in the colours of added and removed lines: the target chip's counts, and
    /// each project's in the list of the header's project picker.
    static func counts(_ additions: Int, _ deletions: Int, font: NSFont) -> NSAttributedString {
        let text = NSMutableAttributedString()
        func add(_ string: String, _ color: RGBA) {
            text.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color.nsColor]))
        }
        guard additions > 0 || deletions > 0 else {
            add("±0", Theme.Color.textMuted)
            return text
        }
        if additions > 0 { add("+\(additions)", Theme.Color.statusDone) }
        if additions > 0, deletions > 0 { add(" ", Theme.Color.textMuted) }
        if deletions > 0 { add("−\(deletions)", Theme.Color.statusError) }
        return text
    }
}

/// The sidebar of the Review mode: the target chip with its `+N −M` as its header row, and CHANGED FILES down to
/// the bottom.
final class ReviewSidebarView: FlippedView, SidebarPaddedContent {
    private let store: ReviewStore
    private weak var project: ProjectStore?
    private let chip = ReviewTargetChip()
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    let fileList: ReviewFileList
    /// The machines of the copies, for the label of one on a server; `nil` shows none.
    private let machines: () -> MachineMarks?
    private var loop: ObservationLoop?

    init(
        store: ReviewStore,
        project: ProjectStore,
        fileList: ReviewFileList,
        machines: @escaping () -> MachineMarks? = { nil }
    ) {
        self.store = store
        self.project = project
        self.fileList = fileList
        self.machines = machines
        super.init(frame: .zero)
        chip.onPress = { [weak self] in self?.showTargets() }
        counts.alignment = .right
        [chip, counts, fileList].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project, let target = store.target else {
            chip.isHidden = true
            counts.isHidden = true
            return
        }
        var look = ReviewTargetLook(target, in: project)
        look.useCounts(of: store)
        chip.isHidden = false
        counts.isHidden = false
        let copy: MarkedThing = target.isMain ? .branch(project.project.root.path) : .workspace(target.path.path)
        chip.show(name: look.name, dot: look.dot, machine: machines()?.machine(of: copy))
        counts.attributedStringValue = look.counts(font: DesignTokens.Text.monoSmall.nsFont)
        needsLayout = true
    }

    /// Opens the list of targets under the chip: your branch, the workspaces, then external worktrees.
    func showTargets() {
        guard let project, let window else { return }
        let menu = ReviewTargetMenu(project: project, store: store) { [weak store] workspace in
            store?.pick(workspace)
        }
        chip.isOn = true
        let anchor = chip.convert(chip.bounds, to: nil)
        menu.show(in: window, below: anchor) { [weak chip] in chip?.isOn = false }
    }

    override func layout() {
        super.layout()
        typealias Dims = ReviewMetrics
        let countsWidth = counts.fittingWidth
        let left = Metrics.sidebarPadding
        let countsRight = Metrics.sidebarTrailingPadding + Dims.targetChipPadding
        place(
            counts,
            x: bounds.width - countsRight - countsWidth,
            height: Dims.targetChipHeight,
            width: countsWidth
        )
        let chipWidth = max(0, bounds.width - left - countsRight - countsWidth - DesignTokens.Space.s6)
        chip.frame = NSRect(x: left, y: 0, width: chipWidth, height: Dims.targetChipHeight)
        let top = Dims.targetChipHeight + Dims.targetChipBottom
        fileList.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    }

    private func place(_ label: TextLabel, x: CGFloat, height: CGFloat, width: CGFloat) {
        let labelHeight = label.fittingSize.height
        label.frame = NSRect(x: x, y: (height - labelHeight) / 2, width: width, height: labelHeight)
    }
}

/// `● fix-reattach ▾`: the copy under review; a click opens the list of targets.
package final class ReviewTargetChip: Surface {
    package var onPress: (() -> Void)?
    /// Highlighted while its menu is open.
    var isOn = false {
        didSet { background = isOn ? Theme.Color.surfaceSelected : nil }
    }
    private let dot = StatusDotView(diameter: ReviewMetrics.targetDot)
    private let label = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    /// The server of a copy there, after its name.
    private let machineLabel = MachineLabelView(name: "", tone: .normal)
    private let chevron = IconView(.chevronDown, size: ReviewMetrics.targetChevron, color: Theme.Color.textMuted)

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        setAccessibilityRole(.popUpButton)
        machineLabel.isHidden = true
        [dot, label, machineLabel, chevron].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(name: String, dot style: DotStyle, machine: MachineSummary? = nil) {
        if machineLabel.isHidden != (machine == nil) {
            machineLabel.isHidden = machine == nil
            needsLayout = true
        }
        if let machine, machineLabel.name != machine.name || machineLabel.tone != machine.health.tone {
            machineLabel.name = machine.name
            machineLabel.tone = machine.health.tone
            needsLayout = true
        }
        guard label.stringValue != name || dot.style != style else { return }
        label.stringValue = name
        dot.style = style
        setAccessibilityLabel("Review target: \(name)")
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        typealias Dims = ReviewMetrics
        let height = bounds.height
        var x = Dims.targetChipPadding
        dot.frame = NSRect(x: x, y: (height - Dims.targetDot) / 2, width: Dims.targetDot, height: Dims.targetDot)
        x += Dims.targetDot + Dims.targetChipGap
        let machineWidth = machineLabel.isHidden ? 0 : machineLabel.fittingWidth + DesignTokens.Space.s6
        let available =
            bounds.width - x - machineWidth - Dims.targetChevron - Dims.targetChipGap - Dims.targetChipPadding
        let width = min(label.fittingWidth, max(0, available))
        place(label, x: x, height: height, width: width)
        x += width
        if !machineLabel.isHidden {
            let side = MachineLabelView.height
            x += DesignTokens.Space.s6
            let labelWidth = machineWidth - DesignTokens.Space.s6
            machineLabel.frame = NSRect(x: x, y: (height - side) / 2, width: labelWidth, height: side)
            x += labelWidth
        }
        x += Dims.targetChipGap
        chevron.frame = NSRect(
            x: x,
            y: (height - Dims.targetChevron) / 2,
            width: Dims.targetChevron,
            height: Dims.targetChevron
        )
    }

    override package func mouseDown(with event: NSEvent) {
        onPress?()
    }

    /// Opens the list of targets, as a click does.
    override package func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }
}
