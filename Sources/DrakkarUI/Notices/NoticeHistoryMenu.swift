import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the history popover: as wide as a notice, `padding: 6px`, at most 470 tall; a group header 28 tall
/// and 4 below what is above it; 2 under a pinned problem; a 1-point line between the rows of a group, in line
/// with their text; the empty state `padding: 28px 16px; gap: 4px`.
private enum HistoryMetrics {
    static let width = Metrics.noticeWidth
    static let maxHeight = Scale.length(470)
    static let padding = DesignTokens.Space.s6
    static let headerHeight = Scale.length(28)
    static let headerGap = DesignTokens.Space.s4
    static let pinnedGap = DesignTokens.Space.s2
    static let lineHeight: CGFloat = 1
    static let lineInset = DesignTokens.Space.s8
    static let emptyTop = DesignTokens.Space.s28
    static let emptySide = DesignTokens.Space.s16
    static let emptyGap = DesignTokens.Space.s4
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
/// The unsolved problems are pinned on top, then what Drakkar told, a group per project with the latest event's
/// group first and the newest row first in each; Drakkar's own notices are the group APP. Rows that say the same
/// one after another show as one with ×N, and a merge shows as one row with the removal of its workspace that
/// followed (``NoticePresenter/historyRows(of:)``).
///
/// Opening it zeroes the bell's count; closing it takes the rings off the missed rows. A link that leads
/// somewhere closes it; after an Undo the row says `Undone` and the popover stays.
final class NoticeHistoryMenu: Surface, OverlayMenu {
    private let store: AppStore
    private let presenter: NoticePresenter
    private let scrollView = ChromeScrollView()
    private let content = ClipWidthView()
    /// What the popover shows, top to bottom.
    private var items: [Item] = []
    /// The rows on show, by notice or problem, kept while they look the same.
    private var rows: [String: NoticeView] = [:]
    private var headers: [String: MenuHeaderView] = [:]
    /// The lines between rows, by the row under them.
    private var lines: [String: Surface] = [:]
    private var empty: EmptyHistoryView?
    private var loop: ObservationLoop?
    private var ticker: Task<Void, Never>?
    private var onClose: (() -> Void)?
    private weak var host: OverlayHost?

    /// One line of the popover.
    private enum Item {
        case row(key: String, view: NoticeView, isPinned: Bool)
        case header(String, view: MenuHeaderView)
        case line(Surface)
        case empty(EmptyHistoryView)

        var view: NSView {
            switch self {
            case .row(_, let view, _): view
            case .header(_, let view): view
            case .line(let view): view
            case .empty(let view): view
            }
        }
    }

    /// Creates the popover of a window.
    ///
    /// - Parameters:
    ///   - store: The app state, whose notice center it shows.
    ///   - presenter: Turns the notices into rows and runs their links.
    init(store: AppStore, presenter: NoticePresenter) {
        self.store = store
        self.presenter = presenter
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.tracksContentWidth = true
        scrollView.documentView = content
        content.onResize = { [weak self] in self?.layoutContent() }
        addSubview(scrollView)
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
        loop = ObservationLoop { [weak self] in self?.render() }
        host.present(self, scrim: false, dismissOnOutsideClick: { [weak self] in self?.close() }, focus: self)
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: HistoryMetrics.tick)
                // The times and the Undo countdowns go by the clock, which nothing observes.
                self?.loop?.renderNow()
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
        var headers: [String: MenuHeaderView] = [:]
        var lines: [String: Surface] = [:]
        var changed = false
    }

    private func render() {
        var pass = Pass()
        addProblems(to: &pass)
        addHistory(to: &pass)
        let order = pass.items.map(\.view)
        if order.map(ObjectIdentifier.init) != items.map(\.view).map(ObjectIdentifier.init) { pass.changed = true }
        let kept = Set(order.map(ObjectIdentifier.init))
        for view in content.subviews where !kept.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        for view in order where view.superview !== content { content.addSubview(view) }
        rows = pass.rows
        headers = pass.headers
        lines = pass.lines
        items = pass.items
        if pass.changed { layoutContent() }
    }

    /// The unsolved problems, pinned on top with the links that solve them.
    private func addProblems(to pass: inout Pass) {
        for problem in store.noticeCenter.problems {
            var face = presenter.face(of: problem)
            // A row names no project, which a problem of the app needs on its second line.
            if face.tab == nil { face.tab = face.project }
            let style = NoticeView.Style.historyRow(time: nil, isMissed: false, isPinned: true)
            addRow("problem:\(problem.id)", face, style: style, isPinned: true, to: &pass)
        }
    }

    /// The rows of the history under their projects' headers, or the empty state.
    private func addHistory(to pass: inout Pass) {
        let center = store.noticeCenter
        let groups = Self.groups(of: center.history)
        guard !groups.isEmpty else {
            if empty == nil { pass.changed = true }
            let view = empty ?? EmptyHistoryView()
            empty = view
            pass.items.append(.empty(view))
            return
        }
        if empty != nil { pass.changed = true }
        empty = nil
        let now = center.now
        for group in groups {
            let header = headers[group.name] ?? Self.header(group.name)
            pass.headers[group.name] = header
            pass.items.append(.header(group.name, view: header))
            for (index, row) in presenter.historyRows(of: group.notices).enumerated() {
                if index > 0 { addLine(above: row.key, to: &pass) }
                let age = ShortAge.text(since: Date(timeIntervalSinceNow: -Self.seconds(now - row.updatedAt)))
                let style = NoticeView.Style.historyRow(time: age, isMissed: row.isMissed, isPinned: false)
                addRow(row.key, row.face, style: style, isPinned: false, to: &pass)
            }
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

    private static func header(_ name: String) -> MenuHeaderView {
        MenuHeaderView(title: name, glyph: nil, glyphColor: Theme.Color.textMuted, icon: nil, trailing: nil)
    }

    /// The history's rows by project, the group with the latest event first, the newest row first in each.
    private static func groups(of history: [Notice]) -> [(name: String, notices: [Notice])] {
        var order: [URL?] = []
        var byProject: [URL?: [Notice]] = [:]
        for notice in history {
            let project = notice.source.project
            if byProject[project] == nil { order.append(project) }
            byProject[project, default: []].append(notice)
        }
        let groups: [(name: String, notices: [Notice])] = order.map { project in
            let notices = (byProject[project] ?? []).sorted { $0.updatedAt > $1.updatedAt }
            let name = project.map { notices.first?.source.projectName ?? $0.lastPathComponent } ?? "APP"
            return (name: name.uppercased(), notices: notices)
        }
        return groups.sorted { ($0.notices.first?.updatedAt ?? .now) > ($1.notices.first?.updatedAt ?? .now) }
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let (seconds, attoseconds) = duration.components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }

    /// Stacks the rows at the clip view's width and sizes the popover to them.
    private func layoutContent() {
        let width = content.frame.width > 0 ? content.frame.width : HistoryMetrics.width - HistoryMetrics.padding * 2
        var y: CGFloat = 0
        for item in items {
            switch item {
            case .row(_, let view, let isPinned):
                let height = view.fittingHeight(width: width)
                view.frame = NSRect(x: 0, y: y, width: width, height: height)
                y += height + (isPinned ? HistoryMetrics.pinnedGap : 0)
            case .header(_, let view):
                y += HistoryMetrics.headerGap
                view.frame = NSRect(x: 0, y: y, width: width, height: HistoryMetrics.headerHeight)
                y += HistoryMetrics.headerHeight
            case .line(let view):
                let inset = HistoryMetrics.lineInset
                view.frame = NSRect(x: inset, y: y, width: width - inset * 2, height: HistoryMetrics.lineHeight)
                y += HistoryMetrics.lineHeight
            case .empty(let view):
                let height = view.fittingHeight(width: width)
                view.frame = NSRect(x: 0, y: y, width: width, height: height)
                y += height
            }
        }
        if content.frame.height != y { content.setFrameSize(NSSize(width: width, height: y)) }
        fitHeight()
        scrollView.tile()
    }

    /// Sizes the popover to its rows, at most ``HistoryMetrics/maxHeight`` and inside the window.
    private func fitHeight() {
        let padding = HistoryMetrics.padding
        var height = min(content.frame.height + padding * 2, HistoryMetrics.maxHeight)
        if let host { height = max(0, min(height, host.bounds.height - DesignTokens.Space.s8 - frame.minY)) }
        if frame.height != height { setFrameSize(NSSize(width: HistoryMetrics.width, height: height)) }
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds.insetBy(dx: HistoryMetrics.padding, dy: HistoryMetrics.padding)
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

/// The history before anything was told: what it is and what comes into it.
private final class EmptyHistoryView: FlippedView {
    private let title = TextLabel("No notifications yet", style: DesignTokens.Text.body, color: Theme.Color.textBody)
    private let detail = TextLabel(
        "What Drakkar tells you stays here until you quit.",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    .wraps()

    init() {
        super.init(frame: .zero)
        title.alignment = .center
        detail.alignment = .center
        [title, detail].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func fittingHeight(width: CGFloat) -> CGFloat {
        let inner = max(0, width - HistoryMetrics.emptySide * 2)
        return HistoryMetrics.emptyTop * 2 + DesignTokens.Text.body.lineHeight + HistoryMetrics.emptyGap
            + detail.fittingHeight(width: inner)
    }

    override func layout() {
        super.layout()
        let inner = max(0, bounds.width - HistoryMetrics.emptySide * 2)
        var y = HistoryMetrics.emptyTop
        let lineHeight = DesignTokens.Text.body.lineHeight
        title.frame = NSRect(x: HistoryMetrics.emptySide, y: y, width: inner, height: lineHeight)
        y += lineHeight + HistoryMetrics.emptyGap
        let height = detail.fittingHeight(width: inner)
        detail.frame = NSRect(x: HistoryMetrics.emptySide, y: y, width: inner, height: height)
    }
}
