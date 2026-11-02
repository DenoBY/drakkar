import AppKit
import DrakkarCore
import DrakkarState

/// The header of the Scratch panel: the agent's mark and the panel's name, its status, the list of sessions, New
/// and Hide.
///
/// A drag moves the panel; a double click puts it back in its default place.
final class ScratchPanelHeader: Surface {
    /// What the header shows.
    struct Content {
        var kind: AgentKind
        var status: AgentStatus
        var word: String
        /// Draws the idle ring in place of the status's dot: nothing runs yet.
        var isStarting: Bool
        var title: String
        var canStartNew: Bool
        var hideTip: String
    }

    let history = ScratchHistoryButton()
    var onHistory: (() -> Void)?
    var onNew: (() -> Void)?
    var onHide: (() -> Void)?
    var onDragBegan: (() -> Void)?
    /// How far the mouse is from the press, in points: right and down are positive.
    var onDrag: ((NSSize) -> Void)?
    var onDragEnded: (() -> Void)?
    var onReset: (() -> Void)?

    private let mark = TextLabel("", style: DesignTokens.Text.small)
    private let name = TextLabel(ScratchStore.name, style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let status = StatusWordView(diameter: Metrics.dotSmall)
    private let new = ChromeButton("New", icon: .plus, style: .toolbar)
    private let hide = ChromeButton(icon: .minus, style: .toolbar)
    private var pressPoint: NSPoint?
    private var isDragging = false

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        new.iconSize = ScratchPanelMetrics.newIcon
        new.leadingPadding = ScratchPanelMetrics.headerButtonPadding
        new.iconTitleGap = ScratchPanelMetrics.headerButtonGap
        new.textFont = DesignTokens.Text.small.nsFont
        new.textColor = Theme.Color.textBody
        new.hoverTextColor = Theme.Color.textPrimary
        hide.iconSize = ScratchPanelMetrics.hideIcon
        hide.textColor = Theme.Color.textBody
        hide.hoverTextColor = Theme.Color.textPrimary
        hide.setAccessibilityLabel("Hide \(ScratchStore.name)")
        new.onPress = { [weak self] in self?.onNew?() }
        hide.onPress = { [weak self] in self?.onHide?() }
        history.onPress = { [weak self] in self?.onHistory?() }
        [mark, name, status, history, new, hide].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ content: Content) {
        mark.stringValue = content.kind.mark
        mark.color = content.kind.markColor
        let color = Self.wordColor(of: content.status)
        if content.isStarting {
            status.show(DotStyle.idle, word: content.word, color: Theme.Color.textMuted)
        } else {
            status.show(content.status, word: content.word, color: color)
        }
        status.showsHalo = !content.isStarting && content.status == .working
        history.show(title: content.title)
        new.isEnabled = content.canStartNew
        hide.toolTip = content.hideTip
        needsLayout = true
    }

    private static func wordColor(of status: AgentStatus) -> RGBA {
        switch status.dotStyle {
        case .waiting: Theme.Color.statusWaiting
        case .error: Theme.Color.statusError
        default: Theme.Color.textMuted
        }
    }

    override func layout() {
        super.layout()
        typealias Dims = ScratchPanelMetrics
        let height = bounds.height
        let gap = DesignTokens.Space.s8
        let buttonTop = (height - Dims.headerButtonHeight) / 2
        var x = Dims.headerLeft
        for label in [mark, name] {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + gap - PaneMetrics.headerSlack
        }
        x += Dims.statusExtraGap + PaneMetrics.headerSlack
        let statusWidth = status.intrinsicContentSize.width
        status.frame = NSRect(x: x, y: 0, width: statusWidth, height: height)
        x += statusWidth + gap
        var right = bounds.width - Dims.headerRight
        hide.frame = NSRect(
            x: right - Dims.headerButtonHeight,
            y: buttonTop,
            width: Dims.headerButtonHeight,
            height: Dims.headerButtonHeight
        )
        right -= Dims.headerButtonHeight + gap
        let newWidth = new.intrinsicContentSize.width
        new.frame = NSRect(x: right - newWidth, y: buttonTop, width: newWidth, height: Dims.headerButtonHeight)
        right -= newWidth + gap
        // The list gives way to the status and the buttons, down to a width that still reads as a control.
        let width = max(Dims.historyMinWidth, min(history.fittingWidth, right - x))
        history.frame = NSRect(x: right - width, y: buttonTop, width: width, height: Dims.headerButtonHeight)
    }

    // MARK: - Dragging

    // A drag must not move the window behind the panel.
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            pressPoint = nil
            onReset?()
            return
        }
        pressPoint = event.locationInWindow
        isDragging = false
        onDragBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressPoint else { return }
        let point = event.locationInWindow
        // Window points grow upwards; the offset grows downwards, as the panel's flipped coordinates do.
        let offset = NSSize(width: point.x - pressPoint.x, height: pressPoint.y - point.y)
        if !isDragging {
            guard abs(offset.width) + abs(offset.height) >= ScratchPanelMetrics.dragThreshold else { return }
            isDragging = true
        }
        NSCursor.closedHand.set()
        onDrag?(offset)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressPoint != nil else { return }
        pressPoint = nil
        if isDragging {
            NSCursor.openHand.set()
            onDragEnded?()
        }
    }
}

/// The header's list of sessions: the current one's name and a chevron; lit while its menu is open.
package final class ScratchHistoryButton: ChromeButton {
    private let label = TextLabel("", style: DesignTokens.Text.small)
    private let chevron = IconView(.chevronDown, size: ScratchPanelMetrics.historyChevron, color: Theme.Color.textBody)

    init() {
        super.init(style: .toolbar)
        [label, chevron].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(title: String) {
        guard label.stringValue != title else { return }
        label.stringValue = title
        setAccessibilityLabel(title)
        needsLayout = true
    }

    /// The width that shows the whole name, up to its limit.
    var fittingWidth: CGFloat {
        typealias Dims = ScratchPanelMetrics
        return min(label.fittingWidth, Dims.historyTitleWidth) + Dims.headerButtonGap + Dims.historyChevron
            + Dims.headerButtonPadding * 2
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
        let color = bright ? Theme.Color.textPrimary : Theme.Color.textBody
        label.color = color
        chevron.color = color
    }

    override package func layout() {
        super.layout()
        typealias Dims = ScratchPanelMetrics
        let side = Dims.historyChevron
        let padding = Dims.headerButtonPadding
        chevron.frame = NSRect(
            x: bounds.width - padding - side,
            y: (bounds.height - side) / 2,
            width: side,
            height: side
        )
        let labelWidth = max(0, chevron.frame.minX - Dims.headerButtonGap - padding)
        place(label, x: padding, height: bounds.height, width: labelWidth)
    }
}

/// The agent's row in a confirmation that it stops: its mark, its session and its status.
final class ScratchAgentRow: FlippedView {
    private let mark: TextLabel
    private let name: TextLabel
    private let status = StatusWordView()

    init(kind: AgentKind, title: String, status: AgentStatus, word: String) {
        mark = TextLabel(kind.mark, style: DesignTokens.Text.body, color: kind.markColor)
        name = TextLabel(title, style: DesignTokens.Text.body, color: Theme.Color.textPrimary)
        self.status.show(status, word: word)
        super.init(frame: .zero)
        [mark, name, self.status].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: 0, height: ScratchPanelMetrics.agentRowHeight)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let gap = DesignTokens.Space.s8
        let markWidth = mark.fittingWidth
        place(mark, x: 0, height: height, width: markWidth)
        let statusWidth = status.intrinsicContentSize.width
        status.frame = NSRect(x: bounds.width - statusWidth, y: 0, width: statusWidth, height: height)
        let nameX = markWidth + gap - PaneMetrics.headerSlack
        place(name, x: nameX, height: height, width: max(0, status.frame.minX - gap - nameX))
    }
}

/// The menu of the sessions of the Scratch panel.
enum ScratchHistoryMenu {
    /// Makes the menu: the current session ticked, the others with room for the tick, then a line when there is
    /// none to go to.
    ///
    /// - Parameters:
    ///   - rows: The sessions, the current one first.
    ///   - currentTitle: The name of the current session as the panel's header shows it.
    ///   - now: The time their ages count from.
    ///   - calendar: The calendar of those ages.
    ///   - pick: Runs when a session is picked.
    /// - Returns: The menu, to show.
    static func make(
        rows: [ScratchHistoryRow],
        currentTitle: String,
        now: Date,
        calendar: Calendar,
        pick: @escaping (ScratchHistoryRow) -> Void
    ) -> PopupMenu {
        var entries: [MenuEntry] = rows.map { row in
            var item = MenuItem(row.isCurrent ? currentTitle : row.title) { pick(row) }
            item.tick = row.isCurrent
            item.isCurrent = row.isCurrent
            item.note = ScratchHistoryTime.when(row.date, now: now, calendar: calendar)
            item.titleColor = Theme.Color.textBody
            return item
        }.map(MenuEntry.item)
        if rows.isEmpty {
            var item = MenuItem(currentTitle)
            item.tick = true
            item.note = ScratchHistoryTime.when(nil, now: now, calendar: calendar)
            item.isCurrent = true
            item.titleColor = Theme.Color.textBody
            entries.append(.item(item))
        }
        let hasEarlier = rows.count > 1
        if !hasEarlier {
            var none = MenuItem("No earlier sessions")
            none.tick = false
            none.isEnabled = false
            none.disabledColor = Theme.Color.textMuted
            entries.append(.item(none))
        }
        let close = KeyHint("Esc", "close")
        return PopupMenu(
            entries,
            width: ScratchPanelMetrics.menuWidth,
            keyHints: hasEarlier ? [KeyHint("↵", "resume"), close] : [close]
        )
    }
}
