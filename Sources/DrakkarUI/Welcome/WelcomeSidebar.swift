import AppKit
import DrakkarCore

/// The left column of Welcome: mark and version, the Projects item, and Settings at the bottom.
///
/// Machines and Connect a server are on the board but wait for remote projects, after v1.
package final class WelcomeSidebar: Surface {
    var onSettings: (() -> Void)?
    private let mark = MarkView()
    private let name = TextLabel("Drakkar", style: DesignTokens.Text.title, color: Theme.Color.textPrimary)
    private let version: TextLabel
    private let projects = WelcomeNavRow(
        icon: PathIconView(Icon.folder.pathData, size: WelcomeMetrics.navIcon, color: Theme.Color.textPrimary),
        title: "Projects"
    )
    private let settings = WelcomeNavRow(
        icon: PathIconView(WelcomeIcon.gear, size: WelcomeMetrics.settingsIcon, color: Theme.Color.textBody),
        title: "Settings"
    )
    private let footerLine = Surface(background: Theme.Color.borderDivider)

    init(version: String) {
        self.version = TextLabel(version, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.right]
        projects.isSelected = true
        projects.trailing.use(DesignTokens.Text.monoSmall)
        settings.trailing.stringValue = "⌘,"
        settings.trailing.use(DesignTokens.Text.monoSmall)
        settings.trailing.color = Theme.Color.textMuted
        settings.gap = DesignTokens.Space.s8
        settings.toolTip = "Settings (⌘,)"
        settings.onClick = { [weak self] _ in self?.onSettings?() }
        [mark, name, self.version, projects, footerLine, settings].forEach(addSubview)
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

        let bottom = bounds.height - inset - Dims.navHeight
        settings.frame = NSRect(x: inset, y: bottom, width: width, height: Dims.navHeight)
        footerLine.frame = NSRect(x: inset, y: bottom - Dims.footerTop - 1, width: width, height: 1)
    }
}

/// An item of the Welcome sidebar: icon, title, a mono note on the right.
package final class WelcomeNavRow: WelcomeHoverRow {
    let trailing = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody)
    var gap = WelcomeMetrics.navPadding
    var isSelected = false {
        didSet { updateLook() }
    }
    private let icon: PathIconView
    private let title: TextLabel

    init(icon: PathIconView, title: String) {
        self.icon = icon
        self.title = TextLabel(title, style: DesignTokens.Text.body, color: Theme.Color.textBody)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        [icon, self.title, trailing].forEach(addSubview)
        updateLook()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateLook() {
        background =
            isSelected ? Theme.Color.surfaceSelected : (isHovered && onClick != nil ? Theme.Color.surfaceSelected : nil)
        title.color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        icon.color = title.color
        if !isSelected, trailing.color != Theme.Color.textMuted { trailing.color = Theme.Color.textBody }
    }

    override package func hoverChanged() {
        updateLook()
    }

    override package func layout() {
        super.layout()
        let padding = WelcomeMetrics.navPadding
        let side = icon.frame.width
        icon.frame = NSRect(x: padding, y: (bounds.height - side) / 2, width: side, height: side)
        let trailingWidth = trailing.fittingWidth
        place(trailing, x: bounds.width - padding - trailingWidth, height: bounds.height, width: trailingWidth)
        let x = padding + side + gap
        place(title, x: x, height: bounds.height, width: max(0, bounds.width - x - trailingWidth - padding))
    }
}
