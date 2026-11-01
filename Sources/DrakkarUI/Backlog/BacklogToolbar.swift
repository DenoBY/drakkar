import AppKit
import DrakkarCore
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

    /// Shows the filters of the screen: hidden while there is nothing to filter, Project only in a folder of
    /// several repositories, each lit while it is set or its menu is open.
    func show() {
        let screen = controller.screen
        let hasChips = !controller.tasks.isEmpty || screen.isFiltered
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
            item.monoTitle = mono
            item.titleColor = count == 0 && !isOn ? Theme.Color.textMuted : color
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
