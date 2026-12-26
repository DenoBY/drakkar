import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

private enum SidebarLimitsMetrics {
    static let paddingY: CGFloat = DesignTokens.Space.s8
    static let paddingX: CGFloat = Metrics.sidebarPadding + DesignTokens.Space.s10
    static let rowHeight: CGFloat = DesignTokens.Size.s20
    static let windowIcon: CGFloat = DesignTokens.Size.s12
    static let summaryWidth = Scale.length(66)
    static let markGap: CGFloat = DesignTokens.Space.s6
    /// `NSTextField` keeps 2 points on each side of its text.
    static let labelInset: CGFloat = 2
    static let tickWidth: CGFloat = 2
    static let tickHeight: CGFloat = 10
    static let tickRing: CGFloat = 1
}

extension ContextLevel {
    fileprivate var limitFill: RGBA {
        self == .normal ? Theme.Color.statusWorking : barColor
    }
}

extension LimitPace.Window {
    fileprivate var icon: Icon {
        switch self {
        case .fiveHour: .clock
        case .week: .calendar
        }
    }
}

/// The subscription limits of the account, so the same whichever pane is in focus.
package final class SidebarLimitsView: Surface {
    private static let redrawInterval: TimeInterval = 60

    private weak var app: (any ProjectWindowApp)?
    private let mark = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textBody)
    private let name = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textBody)
    private let rows = LimitPace.Window.allCases.map { _ in LimitRowView() }
    private var paces: [LimitPace] = []
    private var loop: ObservationLoop?
    private var clock: Timer?

    init(app: (any ProjectWindowApp)?) {
        self.app = app
        super.init()
        isHidden = true
        ([mark, name] + rows).forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    package internal(set) var isListCutAbove = false {
        didSet { if isListCutAbove != oldValue { dividers = isListCutAbove ? [.top] : [] } }
    }

    var contentHeight: CGFloat {
        typealias Dims = SidebarLimitsMetrics
        return paces.isEmpty ? 0 : Dims.paddingY * 2 + Dims.rowHeight * CGFloat(paces.count + 1)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        clock?.invalidate()
        clock = nil
        guard window != nil else { return }
        render()
        clock = Timer.scheduledTimer(withTimeInterval: Self.redrawInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.render() }
        }
    }

    private func render() {
        let isShown = app?.settings.statusBarParts.limits ?? false
        let limits = app?.accountLimits
        let height = contentHeight
        paces = isShown ? limits?.limitPaces(now: Date()) ?? [] : []
        isHidden = paces.isEmpty
        if let agent = app?.settings.mainAgent {
            mark.showMark(of: agent)
            name.stringValue = agent.displayName
        }
        for (index, row) in rows.enumerated() {
            row.isHidden = index >= paces.count
            if index < paces.count { row.show(paces[index]) }
        }
        needsLayout = true
        if contentHeight != height { superview?.needsLayout = true }
    }

    override package func layout() {
        super.layout()
        typealias Dims = SidebarLimitsMetrics
        let width = bounds.width - Dims.paddingX * 2
        let markWidth = mark.fittingWidth
        place(mark, x: Dims.paddingX, top: Dims.paddingY, height: Dims.rowHeight, width: markWidth)
        let nameX = Dims.paddingX + markWidth + Dims.markGap - Dims.labelInset * 3
        let nameWidth = min(name.fittingWidth, max(0, bounds.width - Dims.paddingX - nameX))
        place(name, x: nameX, top: Dims.paddingY, height: Dims.rowHeight, width: nameWidth)
        for (index, row) in rows.enumerated() {
            let y = Dims.paddingY + Dims.rowHeight * CGFloat(index + 1)
            row.agentMarkWidth = markWidth - Dims.labelInset * 2
            row.frame = NSRect(x: Dims.paddingX, y: y, width: width, height: Dims.rowHeight)
        }
    }
}

package final class LimitRowView: Surface {
    var agentMarkWidth: CGFloat = 0 {
        didSet { if agentMarkWidth != oldValue { needsLayout = true } }
    }
    private let icon = IconView(.clock, size: SidebarLimitsMetrics.windowIcon, color: Theme.Color.textMuted)
    package let iconColumn = FlippedView()
    private let summary = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let bar = ActivityBar()
    private let tickRing = Surface(background: Theme.Color.surfaceSidebar)
    private let tick = Surface(background: Theme.Color.textBody)
    package private(set) var pace: LimitPace?

    init() {
        super.init()
        bar.fraction = 0
        summary.alignment = .right
        iconColumn.addSubview(icon)
        [iconColumn, bar, tickRing, tick, summary].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ pace: LimitPace) {
        self.pace = pace
        icon.icon = pace.window.icon
        iconColumn.toolTip = pace.window.name
        summary.stringValue = pace.summary
        summary.color = pace.level.barColor
        bar.fillColor = pace.level.limitFill
        bar.fraction = Double(min(max(pace.percent, 0), 100)) / 100
        tick.isHidden = pace.elapsed == nil
        tickRing.isHidden = pace.elapsed == nil
        toolTip = pace.toolTip()
        needsLayout = true
    }

    override package func isAccessibilityElement() -> Bool { pace != nil }

    override package func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override package func accessibilityLabel() -> String? { pace?.toolTip() }

    override package func layout() {
        super.layout()
        typealias Dims = SidebarLimitsMetrics
        let height = bounds.height
        let barX = agentMarkWidth + Dims.markGap
        iconColumn.frame = NSRect(x: 0, y: 0, width: barX, height: height)
        icon.frame = NSRect(
            x: (agentMarkWidth - Dims.windowIcon) / 2,
            y: (height - Dims.windowIcon) / 2,
            width: Dims.windowIcon,
            height: Dims.windowIcon
        )
        place(
            summary,
            x: bounds.width - Dims.summaryWidth,
            height: height,
            width: Dims.summaryWidth + Dims.labelInset
        )
        let barHeight = Metrics.activityBarHeight
        bar.frame = NSRect(
            x: barX,
            y: (height - barHeight) / 2,
            width: max(0, bounds.width - barX - Dims.summaryWidth),
            height: barHeight
        )
        guard let elapsed = pace?.elapsed else { return }
        let center = bar.frame.minX + (bar.frame.width * elapsed).rounded()
        tick.frame = NSRect(
            x: center - Dims.tickWidth / 2,
            y: (height - Dims.tickHeight) / 2,
            width: Dims.tickWidth,
            height: Dims.tickHeight
        )
        tickRing.frame = tick.frame.insetBy(dx: -Dims.tickRing, dy: -Dims.tickRing)
    }
}
