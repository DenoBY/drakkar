import AppKit
import DrakkarCore
import DrakkarState

/// The column right of the work area that Changes and Ask share: either alone takes its height, both stand one over
/// the other with an edge between them to drag.
///
/// In a window too low for both, Ask has the whole column until it closes.
final class RightColumnView: FlippedView {
    private let project: ProjectStore
    private(set) var changes: NSView?
    private(set) var ask: AskPanelView?
    private let line = Surface(background: Theme.Color.borderControl)
    private let edge = DividerHandle(.vertical)
    /// Share of the height the user dragged Changes to, `nil` for the default; the layout keeps it in limits.
    var wantedShare: Double? {
        didSet { if wantedShare != oldValue { needsLayout = true } }
    }
    private var dragStart: CGFloat = 0

    init(project: ProjectStore) {
        self.project = project
        super.init(frame: .zero)
        [line, edge].forEach(addSubview)
        edge.onBegin = { [weak self] in
            guard let self else { return }
            dragStart = changes?.frame.height ?? 0
        }
        edge.onDrag = { [weak self] offset in
            guard let self, bounds.height > 0 else { return }
            // The handle counts up from the bottom, as for a panel that grows upwards.
            let height = PanelLimits.changesHeight((dragStart - offset) / bounds.height, columnHeight: bounds.height)
            wantedShare = height.map { Double($0 / bounds.height) }
        }
        edge.onEnd = { [weak self] in
            guard let self else { return }
            self.project.windowApp?.panelsApp.shareRightColumn(wantedShare)
        }
        edge.onReset = { [weak self] in self?.project.windowApp?.panelsApp.shareRightColumn(nil) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the panels asked for, each made the first time it shows.
    func show(changes showsChanges: Bool, ask showsAsk: Bool, makeChanges: () -> NSView?, makeAsk: () -> AskPanelView) {
        if showsChanges, changes == nil, let made = makeChanges() {
            changes = made
            addSubview(made, positioned: .below, relativeTo: line)
        }
        if showsAsk, ask == nil {
            let made = makeAsk()
            ask = made
            addSubview(made, positioned: .below, relativeTo: line)
        }
        changes?.isHidden = !showsChanges
        ask?.isHidden = !showsAsk
        [line, edge].forEach { $0.isHidden = !showsChanges || !showsAsk }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let isShared = !line.isHidden
        let changesHeight =
            isShared ? PanelLimits.changesHeight(wantedShare, columnHeight: bounds.height) ?? 0 : bounds.height
        changes?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: changesHeight)
        let askTop = isShared ? changesHeight + Metrics.borderWidth : 0
        ask?.frame = NSRect(x: 0, y: askTop, width: bounds.width, height: max(0, bounds.height - askTop))
        line.frame = NSRect(x: 1, y: changesHeight, width: max(0, bounds.width - 1), height: Metrics.borderWidth)
        let thickness = Metrics.resizeHandleThickness
        edge.frame = NSRect(
            x: 0,
            y: changesHeight - (thickness - 1) / 2,
            width: bounds.width,
            height: thickness
        )
    }
}
