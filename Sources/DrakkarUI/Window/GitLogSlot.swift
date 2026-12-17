import AppKit
import DrakkarCore

/// Sizes of the Git log slot.
///
/// The panel is 340 tall by default; its header is 34 with the "—" button 28×26 at `padding: 0 8px`.
/// Its top edge drags it between the limits below.
enum GitLogMetrics {
    static let height: CGFloat = 340
    /// Lowest the panel can be dragged to: the header and a few rows of the log.
    static let minHeight: CGFloat = 120
    /// Height a dragged panel always leaves the work area above it: the tab strip and the panes in
    /// Workspaces.
    static let workAreaReserve: CGFloat = 160
    static let headerHeight = Scale.length(34)
    static let titleWidth = Scale.length(60)
    static let hideWidth: CGFloat = DesignTokens.Size.s28
    static let hideHeight: CGFloat = DesignTokens.Size.s26
    static let hideIcon: CGFloat = 14
    static let hideRight: CGFloat = DesignTokens.Space.s8
    static let hideTop: CGFloat = DesignTokens.Space.s4
}

/// The frame of the Git log panel (⌘9) at the bottom of the work area in every mode: title row with
/// a hide button, the panel itself below.
final class GitLogSlot: Surface {
    private let title = TextLabel("Git", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let hide = ChromeButton(icon: .minus, style: .toolbar)
    private let header = Surface()
    private let body: NSView?

    init(body: NSView?, onHide: @escaping () -> Void) {
        self.body = body
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.top]
        header.dividers = [.bottom]
        hide.iconSize = GitLogMetrics.hideIcon
        hide.onPress = onHide
        header.addSubview(title)
        header.addSubview(hide)
        addSubview(header)
        if let body { addSubview(body) }
    }

    /// The tooltip of the hide button, with the shortcut of the Git log.
    var hideTip: String? {
        get { hide.toolTip }
        set { hide.toolTip = newValue }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = GitLogMetrics
        // The top divider takes the first point.
        header.frame = NSRect(x: 0, y: 1, width: bounds.width, height: Dims.headerHeight)
        header.place(title, x: DesignTokens.Space.s12, height: Dims.headerHeight, width: Dims.titleWidth)
        hide.frame = NSRect(
            x: bounds.width - Dims.hideRight - Dims.hideWidth,
            y: Dims.hideTop,
            width: Dims.hideWidth,
            height: Dims.hideHeight
        )
        let bodyTop = 1 + Dims.headerHeight
        body?.frame = NSRect(x: 0, y: bodyTop, width: bounds.width, height: max(0, bounds.height - bodyTop))
    }
}
