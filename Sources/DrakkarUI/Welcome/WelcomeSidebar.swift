import AppKit
import DrakkarCore
import DrakkarState

/// The left column of Welcome: mark and version, the Projects item, the machines, and Settings at the bottom.
///
/// Without machines nothing of servers shows. With machines but no server there is only Connect a server… under
/// Projects; with servers, a MACHINES group lists this Mac and each server with its count and status, and a click
/// on one lists only its projects.
package final class WelcomeSidebar: Surface {
    var onSettings: (() -> Void)?
    private var machines: MachinesModel?
    private var machineRows: [WelcomeNavRow] = []
    private let machinesHeader = TextLabel(style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let mark = MarkView()
    private let name = TextLabel("Drakkar", style: DesignTokens.Text.title, color: Theme.Color.textPrimary)
    private let version: TextLabel
    private let projects = WelcomeNavRow(
        icon: PathIconView(Icon.folder.pathData, size: WelcomeMetrics.navIcon, color: Theme.Color.textPrimary),
        title: "Projects"
    )
    private let settings = WelcomeNavRow(
        icon: PathIconView(Icon.gear.pathData, size: WelcomeMetrics.settingsIcon, color: Theme.Color.textBody),
        title: "Settings"
    )
    private let footerLine = Surface(background: Theme.Color.borderDivider)

    init(version: String) {
        self.version = TextLabel(version, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.right]
        projects.isSelected = true
        projects.trailing.use(DesignTokens.Text.monoSmall)
        settings.gap = DesignTokens.Space.s8
        settings.onClick = { [weak self] _ in self?.onSettings?() }
        machinesHeader.stringValue = "MACHINES"
        machinesHeader.isHidden = true
        [mark, name, self.version, projects, machinesHeader, footerLine, settings].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the number of projects next to Projects.
    func show(projectCount: Int) {
        projects.trailing.stringValue = "\(projectCount)"
        projects.needsLayout = true
    }

    /// Shows the machines and how many of `roots` each has; `nil` shows none.
    func show(machines: MachinesModel?, roots: [URL]) {
        self.machines = machines
        machineRows.forEach { $0.removeFromSuperview() }
        machineRows = []
        guard let machines else {
            machinesHeader.isHidden = true
            projects.isSelected = true
            needsLayout = true
            return
        }
        let filter = machines.welcomeFilter
        projects.isSelected = filter == nil
        projects.onClick = filter == nil ? nil : { [weak machines] _ in machines?.welcomeFilter = nil }
        machinesHeader.isHidden = !machines.hasServers
        if machines.hasServers {
            for machine in machines.all {
                let row = WelcomeNavRow(
                    icon: PathIconView(
                        machine.icon.pathData,
                        size: WelcomeMetrics.navIcon,
                        color: Theme.Color.textBody
                    ),
                    title: machine.name,
                    dot: machine.kind == .server ? StatusDotView(machine.health.dot ?? .workingRing) : nil
                )
                row.trailing.use(DesignTokens.Text.monoSmall)
                row.trailing.color = Theme.Color.textMuted
                row.trailing.stringValue = "\(machines.projectCount(on: machine.name, of: roots))"
                row.isSelected = filter == machine.name
                row.onClick = { [weak machines] _ in machines?.filterWelcome(by: machine.name) }
                row.setAccessibilityLabel(machine.name)
                machineRows.append(row)
            }
        }
        let connect = WelcomeNavRow(
            icon: PathIconView(Icon.plus.pathData, size: WelcomeMetrics.navIcon, color: Theme.Color.accentText),
            title: "Connect a server…",
            accent: true
        )
        connect.onClick = { [weak machines] _ in machines?.perform(.connectServer) }
        machineRows.append(connect)
        machineRows.forEach(addSubview)
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        typealias Dims = WelcomeMetrics
        let inset = Metrics.sidebarPadding
        let width = bounds.width - inset * 2 - 1
        var y = Dims.sidebarTop
        let markSize = Dims.brandMark
        mark.frame = NSRect(x: inset + Dims.brandInset, y: y, width: markSize.width, height: markSize.height)
        let textX = mark.frame.maxX + Dims.brandGap
        let nameHeight = DesignTokens.Text.title.lineHeight
        let versionHeight = DesignTokens.Text.monoSmall.lineHeight
        let textTop = y + (markSize.height - nameHeight - versionHeight) / 2
        name.frame = NSRect(x: textX, y: textTop, width: width - textX, height: nameHeight)
        version.frame = NSRect(x: textX, y: textTop + nameHeight, width: width - textX, height: versionHeight)
        y += markSize.height + Dims.brandBottom + DesignTokens.Space.s4
        projects.frame = NSRect(x: inset, y: y, width: width, height: Dims.navHeight)
        y += Dims.navHeight
        if !machinesHeader.isHidden {
            y += Dims.machinesTop
            let headerHeight = DesignTokens.Text.labelCaps.lineHeight
            machinesHeader.frame = NSRect(
                x: inset + Dims.navPadding,
                y: y + (Dims.navHeight - headerHeight) / 2,
                width: width,
                height: headerHeight
            )
            y += Dims.navHeight
        }
        for row in machineRows {
            row.frame = NSRect(x: inset, y: y, width: width, height: Dims.navHeight)
            y += Dims.navHeight
        }

        let bottom = bounds.height - inset - Dims.navHeight
        settings.frame = NSRect(x: inset, y: bottom, width: width, height: Dims.navHeight)
        footerLine.frame = NSRect(x: inset, y: bottom - Dims.footerTop - 1, width: width, height: 1)
    }
}

/// An item of the Welcome sidebar: icon, title, an optional count and status dot on the right.
package final class WelcomeNavRow: WelcomeHoverRow {
    let trailing = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody)
    var gap = WelcomeMetrics.navPadding
    var isSelected = false {
        didSet { updateLook() }
    }
    private let icon: PathIconView
    private let title: TextLabel
    private let dot: StatusDotView?
    /// An action rather than a place: its title and icon in the accent colour.
    private let accent: Bool

    init(icon: PathIconView, title: String, dot: StatusDotView? = nil, accent: Bool = false) {
        self.icon = icon
        self.title = TextLabel(title, style: DesignTokens.Text.body, color: Theme.Color.textBody)
        self.dot = dot
        self.accent = accent
        super.init(cornerRadius: DesignTokens.Radius.sm)
        [icon, self.title, trailing].forEach(addSubview)
        if let dot { addSubview(dot) }
        updateLook()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateLook() {
        background =
            isSelected ? Theme.Color.surfaceSelected : (isHovered && onClick != nil ? Theme.Color.surfaceSelected : nil)
        title.color = accent ? Theme.Color.accentText : isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        icon.color = title.color
    }

    override package func hoverChanged() {
        updateLook()
    }

    override package func layout() {
        super.layout()
        let padding = WelcomeMetrics.navPadding
        let side = icon.frame.width
        icon.frame = NSRect(x: padding, y: (bounds.height - side) / 2, width: side, height: side)
        var right = bounds.width - padding
        if let dot {
            let diameter = Metrics.dotLarge
            dot.frame = NSRect(
                x: right - diameter,
                y: (bounds.height - diameter) / 2,
                width: diameter,
                height: diameter
            )
            right -= diameter + DesignTokens.Space.s8
        }
        let trailingWidth = trailing.fittingWidth
        place(trailing, x: right - trailingWidth, height: bounds.height, width: trailingWidth)
        let x = padding + side + gap
        place(title, x: x, height: bounds.height, width: max(0, bounds.width - x - trailingWidth - padding))
    }
}
