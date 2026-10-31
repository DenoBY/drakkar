import AppKit
import DrakkarCore
import DrakkarState

/// The comparison in place of the code: your buffer against the version on disk, as Merge… shows two columns.
///
/// Each column's lines run one under another; the gutter between them holds both columns' line numbers, the
/// ribbons joining a difference's sides and a ✓ on each side. Waiting differences are red; once a side is chosen,
/// what goes into the file lies on a faint green and what leaves it is struck through.
final class MergeView: FlippedView {
    private let document: EditorDocument
    private let store: FilesStore
    private let header = MergeHeader()
    private let scroll = ChromeScrollView()
    private let canvas = CompareCanvas()
    private let map = MergeMap()
    private var loop: ObservationLoop?
    /// The difference in focus the last render saw.
    private var shownCurrent: Int?
    /// Whether the first layout in a window brought the difference in focus into sight.
    private var hasRevealed = false

    init(document: EditorDocument, store: FilesStore) {
        self.document = document
        self.store = store
        super.init(frame: .zero)
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.tracksContentWidth = true
        scroll.documentView = canvas
        scroll.contentView.postsBoundsChangedNotifications = true
        canvas.onResize = { [weak self] in self?.needsLayout = true }
        canvas.onChoose = { [weak self] index, side in
            guard let self else { return }
            self.store.choose(side, at: index, in: self.document)
        }
        canvas.onFocus = { [weak self] index in
            guard let self else { return }
            self.store.focusDifference(index, in: self.document)
        }
        [header, scroll, map].forEach(addSubview)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification,
            object: scroll.contentView
        )
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    private func render() {
        guard let session = document.merge else { return }
        header.show(agent: session.agent, date: session.date)
        let restarted = canvas.show(CompareCanvas.Content(session), path: document.path)
        map.show(canvas.marks, total: canvas.rows.height)
        needsLayout = true
        let moved = session.current != shownCurrent
        shownCurrent = session.current
        // The focus moved, or the agent wrote the file again: the difference in focus comes into sight on the
        // rows laid out for it.
        guard hasRevealed, window != nil, restarted || moved else { return }
        layoutSubtreeIfNeeded()
        revealCurrent()
    }

    @objc private func scrolled(_ notification: Notification) {
        canvas.follow()
    }

    /// Scrolls the difference in focus into sight when it is out of it, its first rows in both columns at the anchor
    /// a quarter down.
    private func revealCurrent() {
        guard let current = document.merge?.current, window != nil, scroll.contentSize.height > 0 else { return }
        let clip = scroll.contentView
        let visible = clip.bounds
        let lowest = visible.maxY - MergeEditorMetrics.row * 3
        let tops = CompareLayout.columns.compactMap { canvas.top(ofDifference: current, in: $0) }
        guard tops.contains(where: { $0 < visible.minY || $0 > lowest }),
            let offset = canvas.rows.offset(revealing: current, viewport: visible.height)
        else { return }
        clip.scroll(to: NSPoint(x: 0, y: offset))
        scroll.reflectScrolledClipView(clip)
    }

    override func layout() {
        super.layout()
        let mapWidth = FilesMetrics.changeMapWidth
        let headerHeight = MergeEditorMetrics.headerHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width - mapWidth, height: headerHeight)
        scroll.frame = NSRect(
            x: 0,
            y: headerHeight,
            width: bounds.width - mapWidth,
            height: bounds.height - headerHeight
        )
        map.frame = NSRect(x: bounds.width - mapWidth, y: 0, width: mapWidth, height: bounds.height)
        let content = scroll.contentSize
        canvas.frame = NSRect(x: 0, y: 0, width: content.width, height: max(canvas.rows.height, content.height))
        // The rows' height may have brought or hidden the scroller: the titles follow the canvas.
        header.columns = canvas.columns
        // A taller or shorter viewport moves the anchor the columns line up on.
        canvas.follow()
        if !hasRevealed, window != nil, content.height > 0 {
            hasRevealed = true
            revealCurrent()
        }
    }

    override func keyDown(with event: NSEvent) {
        guard Int(event.keyCode) == FilesKeyCode.escape else {
            super.keyDown(with: event)
            return
        }
        store.cancelComparison(document)
    }
}

/// `Yours (not saved) read-only` over your column, `✻ claude's (on disk, 10 s ago) read-only` over the agent's.
private final class MergeHeader: Surface {
    var columns = CompareColumns(width: 0, maxNumber: 0) {
        didSet { if columns != oldValue { needsLayout = true } }
    }
    private let yours = TextLabel("Yours", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let yoursNote = TextLabel("(not saved)", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let star = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.accent)
    private let theirs = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let theirsNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let yoursReadOnly = TextLabel("read-only", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let theirsReadOnly = TextLabel("read-only", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private var shown: (agent: AgentKind?, date: Date)?
    private lazy var clock = AgeClock { [weak self] in self?.updateAge() }

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        // Mixing both versions by hand is rare; the editor does it, not the comparison.
        yoursReadOnly.toolTip = "To change your version: Cancel (Esc), edit it, then Show difference again."
        [yours, yoursNote, yoursReadOnly, star, theirs, theirsNote, theirsReadOnly].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(agent: AgentKind?, date: Date) {
        star.isHidden = agent == nil
        if let agent {
            star.stringValue = agent.mark
            star.color = agent.markColor
        }
        theirs.stringValue = agent.map { "\($0.name)'s" } ?? "On disk"
        shown = (agent, date)
        updateAge()
        clock.start()
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clock.stop() }
    }

    private func updateAge() {
        guard let shown else { return }
        let age = ConflictBanner.age(of: shown.date, now: .now)
        let note = shown.agent == nil ? "(\(age))" : "(on disk, \(age))"
        guard theirsNote.stringValue != note else { return }
        theirsNote.stringValue = note
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let height = bounds.height
        for column in CompareLayout.columns {
            let labels = column == .mine ? [yours, yoursNote] : [star, theirs, theirsNote].filter { !$0.isHidden }
            let readOnly = column == .mine ? yoursReadOnly : theirsReadOnly
            let x = columns.codeX(column)
            let readOnlyWidth = readOnly.fittingWidth
            let end = x + columns.codeWidth(column) - Dims.headerRight - readOnlyWidth
            place(readOnly, x: end, height: height, width: readOnlyWidth)
            var labelX = x + Dims.headerLeft
            for label in labels {
                let width = min(label.fittingWidth, max(0, end - Dims.headerGap - labelX))
                place(label, x: labelX, height: height, width: width)
                labelX += width + Dims.headerGap - DesignTokens.Space.s4
            }
        }
    }
}

/// The map right of the comparison: one mark per difference, red while it waits, green once a side is chosen.
private final class MergeMap: Surface {
    private var views: [Surface] = []

    init() {
        super.init(background: Theme.Color.surfaceTerminal)
        dividers = [.left]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var marks: [MapMark] = []
    private var total: CGFloat = 1

    func show(_ marks: [MapMark], total: CGFloat) {
        self.total = max(total, 1)
        if marks.count != views.count {
            views.forEach { $0.removeFromSuperview() }
            views = marks.map { _ in
                let view = Surface(cornerRadius: FilesMetrics.markRadius)
                addSubview(view)
                return view
            }
        }
        for (view, mark) in zip(views, marks) where view.background != mark.color { view.background = mark.color }
        self.marks = marks
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset = FilesMetrics.changeMapInset
        let top = MergeEditorMetrics.headerHeight
        let height = bounds.height - top
        for (view, mark) in zip(views, marks) {
            view.frame = NSRect(
                x: inset,
                y: top + mark.top / total * height,
                width: bounds.width - inset * 2,
                height: max(DesignTokens.Space.Base.s2, mark.height / total * height)
            )
        }
    }
}
