import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The filters of the bar over the Backlog's list: `Status: All ˅`, `Label: Any ˅` and, in a folder of several
/// repositories, `Project: Any ˅`; a click opens the filter's menu, × clears it.
///
/// The chips hide while the backlog is empty and nothing filters it: there is nothing to filter.
final class BacklogFilterChips {
    let status = FilterChip(name: "Status")
    let label = FilterChip(name: "Label")
    let project = FilterChip(name: "Project")
    private let controller: BacklogController
    /// The menu open under a chip, and its filter.
    private var menu: (facet: BacklogFacet, view: PopupMenu)?

    init(controller: BacklogController) {
        self.controller = controller
        status.emptyValue = "All"
        label.emptyValue = "Any"
        project.emptyValue = "Any"
        for facet in [BacklogFacet.status, .label, .project] {
            let chip = chip(facet)
            chip.onClick = { [weak self] in self?.toggleMenu(facet) }
            chip.onClear = { [weak controller] in controller?.screen.clear(facet) }
        }
    }

    /// The chips in the bar's order, the hidden ones too.
    var all: [FilterChip] { [status, label, project] }

    /// The chips the bar shows, in its order.
    var shown: [FilterChip] { all.filter { !$0.isHidden } }

    private func chip(_ facet: BacklogFacet) -> FilterChip {
        switch facet {
        case .status: status
        case .label: label
        case .project: project
        }
    }

    /// Shows the filters of the screen: hidden while there is nothing to filter or the backlog is still read,
    /// Project only in a folder of several repositories, each lit while it is set or its menu is open.
    func show() {
        let screen = controller.screen
        let hasChips = !controller.isReading && (!controller.tasks.isEmpty || screen.isFiltered)
        status.isHidden = !hasChips
        label.isHidden = !hasChips
        project.isHidden = !hasChips || projectNames.isEmpty
        status.show(value: screen.status?.name, isOpen: menu?.facet == .status)
        // A set label or project reads in mono, as in the list; All and Any read as the status does.
        label.show(
            value: screen.label?.rawValue,
            isOpen: menu?.facet == .label,
            style: screen.label.map { .mono($0.color) } ?? .strong
        )
        project.show(
            value: screen.project,
            isOpen: menu?.facet == .project,
            style: screen.project == nil ? .strong : .mono(Theme.Color.textBody)
        )
    }

    private var projectNames: [String] { controller.project?.backlogProjectNames ?? [] }

    // MARK: - Menus

    private func toggleMenu(_ facet: BacklogFacet) {
        if let menu {
            let wasOpen = menu.facet == facet
            menu.view.close()
            if wasOpen { return }
        }
        let chip = chip(facet)
        guard let window = chip.window, let bar = chip.superview else { return }
        let view = PopupMenu(entries(facet), width: BacklogMetrics.pickMenuWidth)
        menu = (facet, view)
        // A menu that would run past the bar's right edge opens under the chip's right edge instead.
        let fitsRight = chip.frame.minX + BacklogMetrics.pickMenuWidth <= bar.bounds.maxX - DesignTokens.Space.s8
        view.show(
            in: window,
            anchor: chip.convert(chip.bounds, to: nil),
            placement: fitsRight ? .belowLeading : .belowTrailing
        ) { [weak self, weak view] in
            guard let self, self.menu?.view === view else { return }
            self.menu = nil
            self.show()
        }
        show()
    }

    /// All or Any, then each choice, with how many tasks it would show under the other filters; the current
    /// one ticked, a choice nothing falls under pale.
    private func entries(_ facet: BacklogFacet) -> [MenuEntry] {
        let screen = controller.screen
        let names = projectNames
        let counts = screen.counts(controller.tasks, projects: names)
        func choice(
            _ title: String,
            count: Int,
            isOn: Bool,
            mono: Bool = false,
            color: RGBA? = nil,
            pick: @escaping (BacklogScreen) -> Void
        ) -> MenuEntry {
            var item = MenuItem(title) { [weak screen] in
                if let screen { pick(screen) }
            }
            item.tick = isOn
            item.note = "\(count)"
            item.noteColor = isOn ? Theme.Color.textBody : Theme.Color.textMuted
            item.titleLook.isMono = mono
            item.titleLook.color = count == 0 && !isOn ? Theme.Color.textMuted : color
            return .item(item)
        }
        let first: MenuEntry
        let choices: [MenuEntry]
        switch facet {
        case .status:
            first = choice("All", count: counts.all, isOn: screen.status == nil) { $0.status = nil }
            choices = BacklogStatus.allCases.map { status in
                choice(status.name, count: counts.byStatus[status] ?? 0, isOn: screen.status == status) {
                    $0.status = status
                }
            }
        case .label:
            first = choice("Any", count: counts.anyLabel, isOn: screen.label == nil) { $0.label = nil }
            choices = BacklogLabel.allCases.map { label in
                choice(
                    label.rawValue,
                    count: counts.byLabel[label] ?? 0,
                    isOn: screen.label == label,
                    mono: true,
                    color: label.color
                ) { $0.label = label }
            }
        case .project:
            first = choice("Any", count: counts.anyProject, isOn: screen.project == nil) { $0.project = nil }
            choices = names.map { name in
                choice(
                    name,
                    count: counts.byProject[name] ?? 0,
                    isOn: screen.project == name,
                    mono: true,
                    color: Theme.Color.textBody
                ) { $0.project = name }
            }
        }
        return [first, .divider] + choices
    }
}

extension BacklogScreen {
    /// Clears one filter, the × of its chip.
    fileprivate func clear(_ facet: BacklogFacet) {
        switch facet {
        case .status: status = nil
        case .label: label = nil
        case .project: project = nil
        }
    }
}

/// How the bar over the Backlog's list fits its width: Filter, the chips, a gap that takes the rest, `N of M`
/// and New task.
///
/// A narrower bar gives up, in turn: the field's width down to 200, New task's name for a square +, the chips'
/// names, then the field's width down to 160; past that the chips cut their values.
struct BacklogToolbarFit: Equatable {
    /// How far the bar has given up room.
    enum Stage: Int, CaseIterable, Comparable {
        /// Everything whole, the field from 280 down to 200.
        case full
        /// New task is a square +.
        case plusButton
        /// The chips show their values alone.
        case namelessChips
        /// The field from 200 down to 160.
        case narrowField

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        var showsChipNames: Bool { self < .namelessChips }
        var showsPlus: Bool { self >= .plusButton }

        /// How wide the field gets at this stage.
        var fieldWidths: ClosedRange<CGFloat> {
            typealias Dims = BacklogMetrics
            return switch self {
            case .full: Dims.filterShortWidth...Dims.filterWidth
            case .plusButton, .namelessChips: Dims.filterShortWidth...Dims.filterShortWidth
            case .narrowField: Dims.filterNarrowWidth...Dims.filterShortWidth
            }
        }
    }

    /// The widths a chip fits with its name, without it, and without its value either.
    struct Chip: Equatable {
        var named: CGFloat
        var nameless: CGFloat
        var narrowest: CGFloat
    }

    /// What the bar holds besides the field.
    struct Parts: Equatable {
        var chips: [Chip]
        /// The width of `N of M`; `nil` while it is not shown.
        var count: CGFloat?
        var newTask: CGFloat
        var plus: CGFloat
    }

    var stage: Stage
    var fieldWidth: CGFloat
    /// The chips' widths, in the bar's order.
    var chipWidths: [CGFloat]

    /// The first stage at which everything fits a bar `width` wide, the last one when nothing does.
    static func fit(width: CGFloat, parts: Parts) -> Self {
        typealias Dims = BacklogMetrics
        // The field, the chips, the gap that takes the rest, the count and the button, 8 between each two.
        let items = 3 + parts.chips.count + (parts.count == nil ? 0 : 1)
        let fixed = Dims.toolbarPadding * 2 + Dims.toolbarGap * CGFloat(items - 1) + (parts.count ?? 0)
        func chips(at stage: Stage) -> [CGFloat] {
            parts.chips.map { stage.showsChipNames ? $0.named : $0.nameless }
        }
        func room(at stage: Stage) -> CGFloat {
            width - fixed - (stage.showsPlus ? parts.plus : parts.newTask) - chips(at: stage).reduce(0, +)
        }
        let stage = Stage.allCases.first { room(at: $0) >= $0.fieldWidths.lowerBound } ?? .narrowField
        let fieldRoom = room(at: stage)
        let field = min(stage.fieldWidths.upperBound, max(stage.fieldWidths.lowerBound, fieldRoom))
        let widths = chips(at: stage)
        let over = field - fieldRoom
        return Self(
            stage: stage,
            fieldWidth: field,
            chipWidths: over > 0 ? cut(parts.chips, from: widths, by: over) : widths
        )
    }

    /// Narrows the widest chips first, none below its narrowest, until `over` is taken off: long values give
    /// up the most.
    private static func cut(_ chips: [Chip], from widths: [CGFloat], by over: CGFloat) -> [CGFloat] {
        let target = widths.reduce(0, +) - over
        func capped(at cap: CGFloat) -> [CGFloat] {
            zip(chips, widths).map { chip, width in max(chip.narrowest, min(width, cap)) }
        }
        var low: CGFloat = 0
        var high = widths.max() ?? 0
        for _ in 0..<32 {
            let middle = (low + high) / 2
            if capped(at: middle).reduce(0, +) > target { high = middle } else { low = middle }
        }
        return capped(at: low).map { $0.rounded(.down) }
    }
}
