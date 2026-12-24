import AppKit
import DrakkarCore

/// The title bar of the Scratch window: room for the window's buttons, its tabs with "+", free space to drag the window
/// by, and the sessions no tab has open.
///
/// A double click on the free space does nothing: the window neither zooms nor minimizes.
final class ScratchWindowHeader: Surface {
    let tabs = TabStripRow(takesFirstClick: true, narrowsTabs: true)
    let history = ScratchHistoryButton()

    private let tabsEdge = Surface(background: Theme.Color.borderDivider)

    init() {
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.bottom]
        [tabsEdge, tabs, history].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = ScratchWindowMetrics
        // The divider takes the last point of the height.
        let height = bounds.height - 1
        let size = history.fittingSize
        history.frame = NSRect(
            x: bounds.width - Dims.headerRight - size.width,
            y: ((height - size.height) / 2).rounded(),
            width: size.width,
            height: size.height
        )
        tabsEdge.frame = NSRect(x: Dims.headerLeft, y: 0, width: 1, height: height)
        let left = Dims.headerLeft + 1
        let room = history.frame.minX - Dims.freeWidth - left
        tabs.frame = NSRect(x: left, y: 0, width: max(0, room), height: bounds.height)
    }

    // MARK: - Mouse

    // The header moves the window itself, so a press on a control in it never does.
    override var mouseDownCanMoveWindow: Bool { false }

    // A drag moves the window that does not have the keyboard too.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 1 else { return }
        window?.performDrag(with: event)
    }
}

/// The button of the earlier sessions: their icon and a chevron; lit while its menu is open.
package final class ScratchHistoryButton: ChromeButton {
    private let sessionsIcon = IconView(.sessions, size: ScratchWindowMetrics.historyIcon, color: Theme.Color.textMuted)
    private let chevron = IconView(
        .chevronDown,
        size: ScratchWindowMetrics.historyChevron,
        color: Theme.Color.textMuted
    )

    init() {
        super.init(style: .toolbar)
        takesFirstClick = true
        setAccessibilityLabel("Earlier sessions")
        toolTip = "Earlier sessions"
        [sessionsIcon, chevron].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var fittingSize: NSSize {
        typealias Dims = ScratchWindowMetrics
        return NSSize(
            width: Dims.historyIcon + Dims.historyGap + Dims.historyChevron + Dims.historyPadding * 2,
            height: Dims.headerButtonHeight
        )
    }

    override package var isOn: Bool {
        didSet { paint(bright: isOn) }
    }

    override package func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        paint(bright: true)
    }

    override package func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        paint(bright: isOn)
    }

    private func paint(bright: Bool) {
        let color = bright ? Theme.Color.textPrimary : Theme.Color.textMuted
        [sessionsIcon, chevron].forEach { $0.color = color }
    }

    override package func layout() {
        super.layout()
        typealias Dims = ScratchWindowMetrics
        var x = Dims.historyPadding
        for (view, side) in [(sessionsIcon, Dims.historyIcon), (chevron, Dims.historyChevron)] {
            view.frame = NSRect(x: x, y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
            x += side + Dims.historyGap
        }
    }
}
