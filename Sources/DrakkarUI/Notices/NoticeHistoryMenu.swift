import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the history popover: as wide as a notice, `padding: 6px`, at most 470 tall; 2 under a pinned problem;
/// a 1-point line between the rows, in line with their text; 28 above and below the empty state.
private enum HistoryMetrics {
    static let width = Metrics.noticeWidth
    static let maxHeight = Scale.length(470)
    static let padding = DesignTokens.Space.s6
    static let pinnedGap = DesignTokens.Space.s2
    static let groupGap = DesignTokens.Space.s6
    static let lineHeight: CGFloat = 1
    static let lineInset = DesignTokens.Space.s8
    static let headerHeight: CGFloat = DesignTokens.Size.control
    static let headerInset = DesignTokens.Space.s8
    static let muteInset = DesignTokens.Space.s4
    static let emptyTop = DesignTokens.Space.s28
    /// Between the bell and the popover under it.
    static let anchorGap = DesignTokens.Space.s4
    /// How often the times and the time Undo has left move on while the popover is open.
    static let tick = Duration.seconds(1)
}

private enum HistoryKey {
    static let escape: UInt16 = 53
}

/// The history behind the bell in the title bar.
///
/// The button that mutes Drakkar stays on top; under it the unsolved problems, a group of their own, then what Drakkar
/// told, newest first; a row names its project as the notice did. Rows that say the same one after another show as one
/// with ×N, and a merge shows as one row with the removal of its workspace that followed
/// (``NoticePresenter/historyRows(of:)``).
///
/// Opening it zeroes the bell's count; closing it takes the rings off the missed rows. A link that leads
/// somewhere closes it; after an Undo the row says `Undone` and the popover stays.
final class NoticeHistoryMenu: Surface, OverlayMenu {
    private let store: AppStore
    private let presenter: NoticePresenter
    /// The machines' problems and what happened without this Mac; `nil` shows none.
    private let bell: MachineBell?
    /// Settings › Machines, for a machine's problem without a link of its own.
    private let openMachines: () -> Void
    private let scrollView = ChromeScrollView()
    private let content = FlippedView()
    /// What the popover shows, top to bottom.
    private var items: [Item] = []
    /// The rows on show, by notice or problem, kept while they look the same.
    private var rows: [String: NoticeView] = [:]
    /// The lines between rows, by the row under them.
    private var lines: [String: Surface] = [:]
    private var empty: EmptyHistoryView?
    private let title = NoticeHistoryMenu.caption("NOTIFICATIONS")
    private let historyTitle = NoticeHistoryMenu.caption("NOTIFICATIONS")
    private let groupLine = Surface(background: Theme.Color.borderControl)
    private let mute = ChromeButton(icon: .bellOff, style: .icon)
    private var loop: ObservationLoop?
    private(set) var ticker: Task<Void, Never>?
    private var onClose: (() -> Void)?
    private weak var host: OverlayHost?

    /// One line of the popover.
    private enum Item {
        case row(key: String, view: NoticeView, isPinned: Bool)
        case line(Surface)
        case groupLine(Surface)
        case caption(TextLabel)
        case empty(EmptyHistoryView)

        var view: NSView {
            switch self {
            case .row(_, let view, _): view
            case .line(let view), .groupLine(let view): view
            case .caption(let view): view
            case .empty(let view): view
            }
        }
    }

    /// Creates the popover of a window.
    ///
    /// - Parameters:
    ///   - store: The app state, whose notice center it shows.
    ///   - presenter: Turns the notices into rows and runs their links.
    ///   - bell: The machines' problems and what happened without this Mac; `nil` for none.
    ///   - openMachines: Opens Settings › Machines, for a machine's problem without a link of its own.
    init(store: AppStore, presenter: NoticePresenter, bell: MachineBell? = nil, openMachines: @escaping () -> Void = {})
    {
        self.store = store
        self.presenter = presenter
        self.bell = bell
        self.openMachines = openMachines
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.documentView = content
        mute.setAccessibilityIdentifier(NotificationsBell.muteIdentifier)
        mute.onPress = { [weak self] in self?.store.noticeCenter.toggleMute() }
        [title, mute, scrollView].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the popover under `anchor`, right edges aligned, and opens the center's history.
    ///
    /// - Parameters:
    ///   - window: The window to show it in.
    ///   - anchor: The bell, in window coordinates.
    ///   - onClose: Runs when the popover closes for any reason.
    func show(in window: NSWindow, anchor: NSRect, onClose: (() -> Void)? = nil) {
        guard let host = OverlayHost.of(window) else { return }
        host.dismissMenus()
        self.host = host
        self.onClose = onClose
        let rect = host.convert(anchor, from: nil)
        let width = HistoryMetrics.width
        let x = max(DesignTokens.Space.s8, min(rect.maxX - width, host.bounds.width - width - DesignTokens.Space.s8))
        frame = NSRect(x: x, y: rect.maxY + HistoryMetrics.anchorGap, width: width, height: 0)
        store.noticeCenter.openHistory()
        bell?.opened()
        loop = ObservationLoop { [weak self] in self?.render() }
        host.present(self, scrim: false, dismissOnOutsideClick: { [weak self] in self?.close() }, focus: self)
        ticker = Task { [weak self] in
            while (try? await Task.sleep(for: HistoryMetrics.tick)) != nil {
                guard let self, self.window != nil else { return }
                // The times and the Undo countdowns go by the clock, which nothing observes.
                self.loop?.renderNow()
            }
        }
    }

    /// Closes the popover: the missed rows lose their rings.
    func close() {
        guard let host else { return }
        self.host = nil
        loop?.cancel()
        loop = nil
        ticker?.cancel()
        ticker = nil
        host.dismiss(self)
        store.noticeCenter.closeHistory()
        onClose?()
        onClose = nil
    }

    // MARK: - Rows

    /// What one render builds: the lines in order, the views it kept or made, and whether the layout changed.
    private struct Pass {
        var items: [Item] = []
        var rows: [String: NoticeView] = [:]
        var lines: [String: Surface] = [:]
        var changed = false
    }

    private func renderMute() {
        let isMuted = store.noticeCenter.isMuted
        mute.textColor = isMuted ? Theme.Color.accentText : nil
        mute.toolTip =
            isMuted ? "Sounds are off until you click again or restart Drakkar" : "Mute sounds until Drakkar restarts"
        mute.setAccessibilityLabel(isMuted ? "Turn sounds on" : "Mute sounds")
    }

    private func render() {
        renderMute()
        var pass = Pass()
        addProblems(to: &pass)
        let hasProblems = !pass.items.isEmpty
        let caption = hasProblems ? "NEEDS ACTION" : "NOTIFICATIONS"
        if title.stringValue != caption {
            title.stringValue = caption
            needsLayout = true
        }
        if hasProblems { pass.items += [.groupLine(groupLine), .caption(historyTitle)] }
        addHistory(to: &pass)
        let order = pass.items.map(\.view)
        if order.map(ObjectIdentifier.init) != items.map(\.view).map(ObjectIdentifier.init) { pass.changed = true }
        let kept = Set(order.map(ObjectIdentifier.init))
        for view in content.subviews where !kept.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        for view in order where view.superview !== content { content.addSubview(view) }
        rows = pass.rows
        lines = pass.lines
        items = pass.items
        if pass.changed { layoutContent() }
    }

    private static func caption(_ text: String) -> TextLabel {
        TextLabel(text, style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    }

    /// The unsolved problems, pinned on top with the links that solve them.
    private func addProblems(to pass: inout Pass) {
        for problem in store.noticeCenter.problems {
            let face = presenter.face(of: problem)
            let style = NoticeView.Style.historyRow(time: nil, isMissed: false, isPinned: true)
            addRow("problem:\(problem.id)", face, style: style, isPinned: true, to: &pass)
        }
        for row in bell?.rows ?? [] where row.kind == .problem {
            let style = NoticeView.Style.historyRow(time: nil, isMissed: false, isPinned: true)
            addRow("machine:\(row.machine)", face(of: row), style: style, isPinned: true, to: &pass)
        }
    }

    /// A machine's row: its dot, the problem, the link that solves it.
    private func face(of row: MachineBell.Row) -> NoticeFace {
        var face = NoticeFace(mark: .dot(row.kind == .problem ? .error : .waiting), title: row.title, text: row.text)
        face.links = [
            .link(
                NoticeAction(row.link, role: .open) { [weak self] in
                    guard let self else { return }
                    if let request = self.bell?.request(of: row) {
                        self.bell?.machines.perform(request)
                    } else {
                        self.openMachines()
                    }
                }
            )
        ]
        return face
    }

    /// What happened without this Mac, then the machines that need attention, each with the time it began: rows
    /// over the history.
    private func addMachineRows(to pass: inout Pass) -> Bool {
        guard let bell, bell.away != nil || bell.rows.contains(where: { $0.kind == .attention }) else { return false }
        var added = false
        if let away = bell.away {
            let face = NoticeFace(
                mark: .dot(away.waiting > 0 ? .waiting : .done),
                title: away.title,
                text: away.text
            )
            let style = NoticeView.Style.historyRow(time: away.since, isMissed: !bell.awaySeen, isPinned: false)
            addRow("machine:away", face, style: style, isPinned: false, to: &pass)
            added = true
        }
        for row in bell.rows where row.kind == .attention {
            if added { addLine(above: "machine:\(row.machine)", to: &pass) }
            let time = bell.began[row.key].map { ShortAge.text(since: $0) }
            let style = NoticeView.Style.historyRow(time: time, isMissed: false, isPinned: false)
            addRow("machine:\(row.machine)", face(of: row), style: style, isPinned: false, to: &pass)
            added = true
        }
        return added
    }

    /// The rows of the history, newest first, or the empty state.
    private func addHistory(to pass: inout Pass) {
        let center = store.noticeCenter
        let history = presenter.historyRows(of: center.history.sorted { $0.updatedAt > $1.updatedAt })
        let hasMachineRows = addMachineRows(to: &pass)
        guard !history.isEmpty || hasMachineRows else {
            if empty == nil { pass.changed = true }
            let view = empty ?? EmptyHistoryView()
            empty = view
            pass.items.append(.empty(view))
            return
        }
        if empty != nil { pass.changed = true }
        empty = nil
        let now = center.now
        for (index, row) in history.enumerated() {
            if index > 0 || hasMachineRows { addLine(above: row.key, to: &pass) }
            let age = ShortAge.text(since: Date(timeIntervalSinceNow: -Self.seconds(now - row.updatedAt)))
            let style = NoticeView.Style.historyRow(time: age, isMissed: row.isMissed, isPinned: false)
            addRow(row.key, row.face, style: style, isPinned: false, to: &pass)
        }
    }

    /// Adds the line above the row `key`.
    private func addLine(above key: String, to pass: inout Pass) {
        let line = lines[key] ?? Surface(background: Theme.Color.borderDivider)
        pass.lines[key] = line
        pass.items.append(.line(line))
    }

    /// Adds the row `key`: the view on show when it is drawn the same way, else a new one.
    private func addRow(
        _ key: String,
        _ face: NoticeFace,
        style: NoticeView.Style,
        isPinned: Bool,
        to pass: inout Pass
    ) {
        let view: NoticeView
        if let shown = rows[key], shown.style == style {
            if shown.face.look != face.look { pass.changed = true }
            shown.update(face)
            view = shown
        } else {
            view = NoticeView(face, style: style)
            view.onAction = { [weak self] action in
                if action.role == .open { self?.close() }
            }
            pass.changed = true
        }
        pass.rows[key] = view
        pass.items.append(.row(key: key, view: view, isPinned: isPinned))
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let (seconds, attoseconds) = duration.components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }

    /// Stacks the rows and sizes the popover to them.
    private func layoutContent() {
        let width = HistoryMetrics.width - HistoryMetrics.padding * 2
        let fullWidth = HistoryMetrics.width - borderWidth * 2
        let side = HistoryMetrics.padding - borderWidth
        var y: CGFloat = 0
        if case .row(_, _, isPinned: true)? = items.first { y = HistoryMetrics.groupGap }
        for item in items {
            switch item {
            case .row(_, let view, let isPinned):
                let height = view.fittingHeight(width: width)
                view.frame = NSRect(x: side, y: y, width: width, height: height)
                y += height + (isPinned ? HistoryMetrics.pinnedGap : 0)
            case .line(let view):
                let inset = HistoryMetrics.lineInset
                view.frame = NSRect(x: side + inset, y: y, width: width - inset * 2, height: HistoryMetrics.lineHeight)
                y += HistoryMetrics.lineHeight
            case .groupLine(let view):
                y += HistoryMetrics.groupGap - HistoryMetrics.pinnedGap
                view.frame = NSRect(x: 0, y: y, width: fullWidth, height: HistoryMetrics.lineHeight)
                y += HistoryMetrics.lineHeight + HistoryMetrics.groupGap
            case .caption(let view):
                let height = HistoryMetrics.headerHeight
                content.place(
                    view,
                    x: side + HistoryMetrics.headerInset,
                    top: y,
                    height: height,
                    width: view.fittingWidth
                )
                y += height
            case .empty(let view):
                let height = view.fittingHeight(width: width)
                view.frame = NSRect(x: side, y: y, width: width, height: height)
                y += height
            }
        }
        let size = NSSize(width: fullWidth, height: y)
        if content.frame.size != size { content.setFrameSize(size) }
        fitHeight()
        scrollView.tile()
    }

    /// Sizes the popover to its rows, at most ``HistoryMetrics/maxHeight`` and inside the window.
    private func fitHeight() {
        let padding = HistoryMetrics.padding
        let rows = content.frame.height + HistoryMetrics.headerHeight + padding * 2
        var height = min(rows, HistoryMetrics.maxHeight)
        if let host { height = max(0, min(height, host.bounds.height - DesignTokens.Space.s8 - frame.minY)) }
        if frame.height != height { setFrameSize(NSSize(width: HistoryMetrics.width, height: height)) }
    }

    override func layout() {
        super.layout()
        let padding = HistoryMetrics.padding
        let header = HistoryMetrics.headerHeight
        place(title, x: padding + HistoryMetrics.headerInset, top: padding, height: header, width: title.fittingWidth)
        let side = mute.intrinsicContentSize
        mute.frame = NSRect(
            x: bounds.width - padding - HistoryMetrics.muteInset - side.width,
            y: padding + (header - side.height) / 2,
            width: side.width,
            height: side.height
        )
        scrollView.frame = NSRect(
            x: borderWidth,
            y: padding + header,
            width: bounds.width - borderWidth * 2,
            height: max(0, bounds.height - header - padding * 2)
        )
    }

    // MARK: - Keys

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == HistoryKey.escape {
            close()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

/// The history before anything was told: what it is and what comes into it, an ``EmptyStateView`` with room above
/// and below.
private final class EmptyHistoryView: FlippedView {
    private let state = EmptyStateView(
        title: "No notifications yet",
        message: "What Drakkar tells you stays here until you quit."
    )

    init() {
        super.init(frame: .zero)
        addSubview(state)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func fittingHeight(width: CGFloat) -> CGFloat {
        HistoryMetrics.emptyTop * 2 + state.fittingHeight(width: width)
    }

    override func layout() {
        super.layout()
        state.frame = bounds
    }
}
