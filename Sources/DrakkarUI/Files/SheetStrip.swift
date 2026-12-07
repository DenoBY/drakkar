import AppKit
import DrakkarCore

/// The strip of a workbook's sheets under its table, as Excel and Numbers have it: a tab per sheet, the one shown lit.
///
/// It scrolls sideways when the tabs do not fit; a long name is cut and shows whole in its tooltip.
final class SheetStrip: Surface {
    /// Runs with the index of the sheet a click picks.
    var onPick: ((Int) -> Void)?

    private let scroll = ChromeScrollView()
    private let row = FlippedView()
    private var tabs: [SheetTab] = []

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = row
        addSubview(scroll)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Sheets")
    }

    /// The names on the tabs, in the workbook's order.
    var names: [String] { tabs.map(\.name) }

    /// Shows a tab for each of `names`, `selected` lit.
    func show(_ names: [String], selected: Int) {
        if names != self.names {
            tabs.forEach { $0.removeFromSuperview() }
            tabs = names.enumerated().map { index, name in
                let tab = SheetTab(name: name)
                tab.onPress = { [weak self] in self?.onPick?(index) }
                row.addSubview(tab)
                return tab
            }
            needsLayout = true
        }
        select(selected)
    }

    /// Lights the tab of `index` and scrolls it into view.
    func select(_ index: Int) {
        for (position, tab) in tabs.enumerated() { tab.isLit = position == index }
        layoutSubtreeIfNeeded()
        if tabs.indices.contains(index) { row.scrollToVisible(tabs[index].frame) }
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        scroll.frame = bounds
        var x = Dims.sheetStripPadding
        let top = ((bounds.height - Dims.sheetTabHeight) / 2).rounded()
        for tab in tabs {
            tab.frame = NSRect(x: x, y: top, width: tab.fittingWidth, height: Dims.sheetTabHeight)
            x += tab.frame.width + Dims.sheetTabGap
        }
        let width = max(bounds.width, x - Dims.sheetTabGap + Dims.sheetStripPadding)
        row.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
    }

    // MARK: - What a scenario reads

    /// The lit tab's index; `nil` when none is.
    var selectedIndex: Int? { tabs.firstIndex(where: \.isLit) }

    /// The middle of a sheet's tab, in window coordinates.
    func tabPoint(_ index: Int) -> NSPoint? {
        guard tabs.indices.contains(index) else { return nil }
        let tab = tabs[index]
        return tab.convert(NSPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: nil)
    }
}

/// A sheet's tab in the strip: its name, lit while its sheet is shown, lit faintly under the pointer.
private final class SheetTab: Surface {
    let name: String
    var onPress: (() -> Void)?
    var isLit = false {
        didSet { if isLit != oldValue { restyle() } }
    }
    private let label: TextLabel
    private var isHovered = false

    init(name: String) {
        self.name = name
        label = TextLabel(
            name,
            font: DesignTokens.Text.body.resized(to: Scale.font(FilesMetrics.sheetTabFont)),
            color: Theme.Color.textBody
        )
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(name)
        let padding = FilesMetrics.sheetTabPadding * 2
        toolTip = label.fittingWidth + padding > FilesMetrics.sheetTabMaxWidth ? name : nil
        restyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The width the name needs with its padding, no wider than the longest a tab gets.
    var fittingWidth: CGFloat {
        min(FilesMetrics.sheetTabMaxWidth, ceil(label.fittingWidth) + FilesMetrics.sheetTabPadding * 2)
    }

    override func layout() {
        super.layout()
        let padding = FilesMetrics.sheetTabPadding
        place(label, x: padding, height: bounds.height, width: max(0, bounds.width - padding * 2))
    }

    override func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        restyle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        restyle()
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    private func restyle() {
        background = isLit ? Theme.Color.surfacePressed : isHovered ? Theme.Color.surfaceSelected : nil
        label.color = isLit ? Theme.Color.textPrimary : Theme.Color.textBody
        setAccessibilityValue(isLit)
    }
}
