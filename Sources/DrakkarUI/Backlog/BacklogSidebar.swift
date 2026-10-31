import AppKit
import DrakkarCore
import DrakkarState

/// The sidebar of the Backlog mode under the mode items: STATUS, LABELS and, in a folder of several
/// repositories, PROJECTS, each choice with its count; the filters work together.
///
/// The labels and projects hide while the backlog is empty: there is nothing to filter.
final class BacklogSidebar: NSView {
    private let controller: BacklogController
    private let statusLabel = SectionLabel()
    private let labelsLabel = SectionLabel()
    private let projectsLabel = SectionLabel()
    private var statusRows: [FilterRow] = []
    private var labelRows: [FilterRow] = []
    private var projectRows: [FilterRow] = []
    private var loop: ObservationLoop?

    init(controller: BacklogController) {
        self.controller = controller
        super.init(frame: .zero)
        statusLabel.text = "STATUS"
        labelsLabel.text = "LABELS"
        projectsLabel.text = "PROJECTS"
        [statusLabel, labelsLabel, projectsLabel].forEach(addSubview)
        let statuses: [BacklogStatus?] = [nil] + BacklogStatus.allCases
        statusRows = statuses.map { status in
            let row = FilterRow(title: status?.name ?? "All")
            row.onPick = { [weak controller] in controller?.screen.status = status }
            addSubview(row)
            return row
        }
        labelRows = BacklogLabel.allCases.map { label in
            let row = FilterRow(chip: label.rawValue, color: label.color)
            row.onPick = { [weak controller] in
                guard let screen = controller?.screen else { return }
                screen.label = screen.label == label ? nil : label
            }
            addSubview(row)
            return row
        }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    private func render() {
        let screen = controller.screen
        let tasks = controller.tasks
        let projects = controller.project?.backlogProjectNames ?? []
        let counts = screen.counts(tasks, projects: projects)
        let statuses: [BacklogStatus?] = [nil] + BacklogStatus.allCases
        for (row, status) in zip(statusRows, statuses) {
            row.show(isSelected: screen.status == status, count: status.map { counts.byStatus[$0] ?? 0 } ?? counts.all)
        }
        for (row, label) in zip(labelRows, BacklogLabel.allCases) {
            row.show(isSelected: screen.label == label, count: counts.byLabel[label] ?? 0)
        }
        if projectRows.map(\.title) != projects {
            projectRows.forEach { $0.removeFromSuperview() }
            projectRows = projects.map { name in
                let row = FilterRow(mono: name)
                row.onPick = { [weak controller] in
                    guard let screen = controller?.screen else { return }
                    screen.project = screen.project == name ? nil : name
                }
                addSubview(row)
                return row
            }
        }
        for (row, name) in zip(projectRows, projects) {
            row.show(isSelected: screen.project == name, count: counts.byProject[name] ?? 0)
        }
        let hasTasks = !tasks.isEmpty
        labelsLabel.isHidden = !hasTasks
        labelRows.forEach { $0.isHidden = !hasTasks }
        projectsLabel.isHidden = !hasTasks || projects.isEmpty
        projectRows.forEach { $0.isHidden = !hasTasks }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        let width = bounds.width
        var y: CGFloat = 0
        func stack(_ label: SectionLabel, _ rows: [FilterRow], gap: CGFloat) {
            guard !label.isHidden else { return }
            y += gap
            label.frame = NSRect(x: 0, y: y, width: width, height: Dims.sectionHeight)
            y += Dims.sectionHeight
            for row in rows where !row.isHidden {
                row.frame = NSRect(x: 0, y: y, width: width, height: Dims.filterRow)
                y += Dims.filterRow
            }
        }
        stack(statusLabel, statusRows, gap: 0)
        stack(labelsLabel, labelRows, gap: Dims.sectionGap)
        stack(projectsLabel, projectRows, gap: Dims.sectionGap)
    }
}

/// One choice of the Backlog's filters: a name, a label chip or a mono project, and its count.
private final class FilterRow: Surface {
    var onPick: (() -> Void)?
    let title: String
    private let name: TextLabel?
    private let chip: BacklogChip?
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var isSelected = false
    private var isHovered = false {
        didSet { updateBackground() }
    }

    init(title: String) {
        self.title = title
        name = TextLabel(title, font: Typography.row, color: Theme.Color.textBody)
        chip = nil
        super.init(cornerRadius: DesignTokens.Radius.sm)
        setUp()
    }

    init(chip text: String, color: RGBA) {
        title = text
        name = nil
        chip = BacklogChip(text, color: color)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        setUp()
    }

    init(mono text: String) {
        title = text
        name = TextLabel(text, font: BacklogType.number, color: Theme.Color.textBody)
        chip = nil
        super.init(cornerRadius: DesignTokens.Radius.sm)
        setUp()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setUp() {
        showsPointingHand = true
        count.alignment = .right
        [name, chip, count].compactMap(\.self).forEach(addSubview)
    }

    func show(isSelected: Bool, count value: Int) {
        self.isSelected = isSelected
        count.stringValue = "\(value)"
        count.color = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        name?.color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        updateBackground()
        needsLayout = true
    }

    private func updateBackground() {
        background =
            isSelected ? Theme.Color.surfaceSelected : (isHovered ? Theme.Color.surfaceSelected : nil)
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        let countWidth = count.fittingWidth
        place(count, x: bounds.width - Dims.filterPadding - countWidth, height: bounds.height, width: countWidth)
        let room = bounds.width - Dims.filterPadding * 2 - countWidth - Dims.filterGap
        if let name { place(name, x: Dims.filterPadding, height: bounds.height, width: min(name.fittingWidth, room)) }
        if let chip {
            let size = chip.fittingSize
            chip.frame = NSRect(
                x: Dims.filterPadding,
                y: (bounds.height - size.height) / 2,
                width: size.width,
                height: size.height
            )
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self && $0.options.contains(.mouseEnteredAndExited) }
            .forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        onPick?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { title }
    override func accessibilityValue() -> Any? { count.stringValue }
    override func isAccessibilitySelected() -> Bool { isSelected }

    override func accessibilityPerformPress() -> Bool {
        onPick?()
        return true
    }
}
