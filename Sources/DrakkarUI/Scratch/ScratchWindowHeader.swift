import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The header of the Scratch window, which is also its title bar: room for the window's buttons, the agent's mark
/// and the window's name, its status, the list of sessions and New.
///
/// A drag on its free space moves the window. A double click does nothing: the window neither zooms nor minimizes.
final class ScratchWindowHeader: Surface {
    /// What the header shows.
    struct Content {
        var kind: AgentKind
        var status: AgentStatus
        var word: String
        /// Draws the idle ring in place of the status's dot: nothing runs yet.
        var isStarting: Bool
        /// How the agent on a server is reached, when not plainly: its word in place of the status's.
        var link: PaneLink?
        /// The round trip to the server the agent runs on, before the status: none on this Mac and while the link is
        /// down.
        var roundTrip: RoundTrip?
        /// The machine the agent runs on, for the round trip's tooltip.
        var machine: String
        var title: String
        var canStartNew: Bool
    }

    let history = ScratchHistoryButton()
    /// The machine the session runs on, with its menu; hidden while there is no server.
    let machine = ScratchMachineButton()
    var onHistory: (() -> Void)?
    var onNew: (() -> Void)?
    var onMachine: (() -> Void)?

    private let mark = TextLabel("", style: DesignTokens.Text.small)
    private let name = TextLabel(ScratchStore.name, style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let status = StatusWordView(diameter: Metrics.dotSmall)
    private let roundTrip = TextLabel.roundTrip()
    private var shownRoundTrip: RoundTrip?
    private let new = FirstClickButton("New", icon: .plus, style: .toolbar)

    init() {
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.bottom]
        new.iconSize = ScratchWindowMetrics.newIcon
        new.leadingPadding = ScratchWindowMetrics.headerButtonPadding
        new.iconTitleGap = ScratchWindowMetrics.headerButtonGap
        new.textFont = DesignTokens.Text.small.nsFont
        new.textColor = Theme.Color.textBody
        new.hoverTextColor = Theme.Color.textPrimary
        new.onPress = { [weak self] in self?.onNew?() }
        history.onPress = { [weak self] in self?.onHistory?() }
        machine.onPress = { [weak self] in self?.onMachine?() }
        machine.isHidden = true
        [mark, name, machine, roundTrip, status, history, new].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ content: Content) {
        mark.showMark(of: content.kind)
        let color = Self.wordColor(of: content.status)
        if let link = content.link {
            // A link that comes back by itself is grey, as nothing runs here meanwhile; a session lost is red.
            let style = link.isQuiet ? DotStyle.idle : DotStyle.error
            status.show(style, word: link.word, color: link.isQuiet ? Theme.Color.textMuted : Theme.Color.statusError)
        } else if content.isStarting {
            status.show(DotStyle.idle, word: content.word, color: Theme.Color.textMuted)
        } else {
            status.show(content.status, word: content.word, color: color)
        }
        status.showsHalo = !content.isStarting && content.link == nil && content.status == .working
        shownRoundTrip = RoundTrip.shown(content.roundTrip, link: content.link)
        roundTrip.show(shownRoundTrip, to: content.machine)
        history.show(title: content.title)
        new.isEnabled = content.canStartNew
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
        typealias Dims = ScratchWindowMetrics
        // The divider takes the last point of the height.
        let height = bounds.height - 1
        let gap = DesignTokens.Space.s8
        let buttonTop = ((height - Dims.headerButtonHeight) / 2).rounded()
        var x = Dims.headerLeft
        for label in [mark, name] {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + gap - PaneMetrics.headerSlack
        }
        if !machine.isHidden {
            let width = machine.fittingWidth
            machine.frame = NSRect(x: x, y: buttonTop, width: width, height: Dims.headerButtonHeight)
            x += width
        }
        x += Dims.statusExtraGap + PaneMetrics.headerSlack
        var right = bounds.width - Dims.headerRight
        let newWidth = new.intrinsicContentSize.width
        new.frame = NSRect(x: right - newWidth, y: buttonTop, width: newWidth, height: Dims.headerButtonHeight)
        right -= newWidth + gap
        let statusWidth = status.intrinsicContentSize.width
        // The list shrinks to its least width before the round trip goes.
        if shownRoundTrip == nil {
            roundTrip.isHidden = true
        } else {
            let width = roundTrip.fittingWidth
            let spacing = DesignTokens.Space.s12
            roundTrip.isHidden = !RoundTrip.fits(
                room: right - x - statusWidth - gap,
                width: width + spacing,
                minimum: Dims.historyMinWidth
            )
            if !roundTrip.isHidden {
                place(roundTrip, x: x, height: height, width: width)
                x += width + spacing - PaneMetrics.headerSlack
            }
        }
        status.frame = NSRect(x: x, y: 0, width: statusWidth, height: height)
        x += statusWidth + gap
        // The list gives way to the status and New, down to a width that still reads as a control.
        let width = max(Dims.historyMinWidth, min(history.fittingWidth, right - x))
        history.frame = NSRect(x: right - width, y: buttonTop, width: width, height: Dims.headerButtonHeight)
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

/// A button of the header, which a click reaches while another window has the keyboard.
private final class FirstClickButton: ChromeButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The header's machine: its icon, its name and a chevron; lit while its menu is open.
package final class ScratchMachineButton: ChromeButton {
    private let machineIcon = IconView(.mac, size: ScratchWindowMetrics.historyChevron, color: Theme.Color.textMuted)
    private let label = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let chevron = IconView(
        .chevronDown,
        size: ScratchWindowMetrics.historyChevron,
        color: Theme.Color.textMuted
    )

    init() {
        super.init(style: .toolbar)
        [machineIcon, label, chevron].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ machine: MachineSummary) {
        machineIcon.icon = machine.icon
        label.stringValue = machine.name
        setAccessibilityLabel("Machine: \(machine.name)")
        needsLayout = true
    }

    var fittingWidth: CGFloat {
        typealias Dims = ScratchWindowMetrics
        return Dims.historyChevron * 2 + label.fittingWidth + Dims.headerButtonGap * 2 + Dims.headerButtonPadding * 2
    }

    override package var isOn: Bool {
        didSet { paint(bright: isOn) }
    }

    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
        [machineIcon, chevron].forEach { $0.color = color }
        label.color = color
    }

    override package func layout() {
        super.layout()
        typealias Dims = ScratchWindowMetrics
        let side = Dims.historyChevron
        var x = Dims.headerButtonPadding
        machineIcon.frame = NSRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
        x += side + Dims.headerButtonGap
        let labelWidth = label.fittingWidth
        place(label, x: x, height: bounds.height, width: labelWidth)
        x += labelWidth + Dims.headerButtonGap
        chevron.frame = NSRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
    }
}

/// The header's list of sessions: the current one's name and a chevron; lit while its menu is open.
package final class ScratchHistoryButton: ChromeButton {
    private let label = TextLabel("", style: DesignTokens.Text.small)
    private let chevron = IconView(.chevronDown, size: ScratchWindowMetrics.historyChevron, color: Theme.Color.textBody)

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
        typealias Dims = ScratchWindowMetrics
        return min(label.fittingWidth, Dims.historyTitleWidth) + Dims.headerButtonGap + Dims.historyChevron
            + Dims.headerButtonPadding * 2
    }

    override package var isOn: Bool {
        didSet { paint(bright: isOn) }
    }

    // A click reaches it while another window has the keyboard.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
        typealias Dims = ScratchWindowMetrics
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

/// The menu of the sessions of the Scratch window.
enum ScratchHistoryMenu {
    /// Makes the menu: the current session ticked, the others with room for the tick, then a line when there is
    /// none to go to.
    ///
    /// - Parameters:
    ///   - rows: The sessions, the current one first.
    ///   - currentTitle: The name of the current session as the window's header shows it.
    ///   - now: The time their ages count from.
    ///   - calendar: The calendar of those ages.
    ///   - machine: The server of a session, for its label; `nil` for this Mac's.
    ///   - pick: Runs when a session is picked.
    /// - Returns: The menu, to show.
    static func make(
        rows: [ScratchHistoryRow],
        currentTitle: String,
        now: Date,
        calendar: Calendar,
        machine: (ScratchHistoryRow) -> MachineSummary? = { _ in nil },
        pick: @escaping (ScratchHistoryRow) -> Void
    ) -> PopupMenu {
        var entries: [MenuEntry] = rows.map { row in
            var item = MenuItem(row.isCurrent ? currentTitle : row.title) { pick(row) }
            // A session of a server: its label; one of a machine that does not answer cannot be resumed.
            if let server = machine(row) {
                item.tag = server.name
                if !server.health.isReachable {
                    item.isEnabled = false
                    item.disabledColor = Theme.Color.textMuted
                }
            }
            item.tick = row.isCurrent
            item.isCurrent = row.isCurrent
            item.note = SessionDates.short(row.date, now: now, calendar: calendar)
            item.titleColor = Theme.Color.textBody
            return item
        }.map(MenuEntry.item)
        if rows.isEmpty {
            var item = MenuItem(currentTitle)
            item.tick = true
            item.note = SessionDates.short(nil, now: now, calendar: calendar)
            item.isCurrent = true
            item.titleColor = Theme.Color.textBody
            entries.append(.item(item))
        }
        if rows.count <= 1 {
            var none = MenuItem("No earlier sessions")
            none.tick = false
            none.isEnabled = false
            none.disabledColor = Theme.Color.textMuted
            entries.append(.item(none))
        }
        return PopupMenu(entries, width: ScratchWindowMetrics.menuWidth)
    }
}
