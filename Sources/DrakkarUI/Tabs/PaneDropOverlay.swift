import AppKit
import DrakkarCore

/// What lights over the panes while a pane header is dragged (`PaneToTab.dc.html`, pictures 11–16):
/// the half the pane would take or the whole pane with "Swap", and a dashed frame on the dragged
/// pane's own place.
final class PaneDropOverlay: FlippedView {
    private let lit = Surface(
        background: PaneDragMetrics.zoneFill,
        border: Theme.Color.accent,
        cornerRadius: PaneDragMetrics.zoneRadius
    )
    private let chip = SwapChip()
    private var ownFrame: NSRect?
    private lazy var dashed = DrawingView { [weak self] _ in self?.drawDashedFrame() }

    override init(frame: NSRect) {
        super.init(frame: frame)
        [lit, dashed, chip].forEach(addSubview)
        clear()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Lights `zone` (this view's coordinates), with the Swap chip in its middle when `swap`, and a
    /// dashed frame at `own`, the pane's full bounds where its focus frame sits.
    func show(zone: NSRect?, swap: Bool, own: NSRect?) {
        lit.isHidden = zone == nil
        if let zone { lit.frame = zone }
        chip.isHidden = !swap || zone == nil
        if let zone, swap {
            let size = NSSize(width: chip.fittingWidth, height: PaneDragMetrics.chipHeight)
            chip.frame = NSRect(
                x: (zone.midX - size.width / 2).rounded(),
                y: (zone.midY - size.height / 2).rounded(),
                width: size.width,
                height: size.height
            )
        }
        ownFrame = own
        dashed.isHidden = own == nil
        dashed.frame = bounds
        dashed.needsDisplay = true
    }

    /// Nothing lit.
    func clear() {
        show(zone: nil, swap: false, own: nil)
    }

    private func drawDashedFrame() {
        guard let ownFrame else { return }
        let rect = ownFrame.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(
            roundedRect: rect,
            xRadius: PaneDragMetrics.zoneRadius,
            yRadius: PaneDragMetrics.zoneRadius
        )
        path.lineWidth = 1
        path.setLineDash(PaneDragMetrics.dash, count: PaneDragMetrics.dash.count, phase: 0)
        Theme.Color.accent.nsColor.setStroke()
        path.stroke()
    }
}

/// The "Swap" chip in the middle of a pane a dragged pane would trade places with.
private final class SwapChip: Surface {
    private let icon = IconView(.swap, size: PaneDragMetrics.chipIcon, color: Theme.Color.statusWaiting)
    private let label = TextLabel("Swap", style: DesignTokens.Text.small, color: Theme.Color.statusWaiting)

    init() {
        super.init(
            background: PaneDragMetrics.ghostFill,
            border: Theme.Color.accent,
            cornerRadius: PaneDragMetrics.zoneRadius
        )
        [icon, label].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat {
        ceil(PaneDragMetrics.chipPadding * 2 + PaneDragMetrics.chipIcon + PaneDragMetrics.chipGap + label.fittingWidth)
    }

    override func layout() {
        super.layout()
        let side = PaneDragMetrics.chipIcon
        icon.frame = NSRect(x: PaneDragMetrics.chipPadding, y: (bounds.height - side) / 2, width: side, height: side)
        let x = PaneDragMetrics.chipPadding + side + PaneDragMetrics.chipGap
        place(label, x: x, height: bounds.height, width: label.fittingWidth)
    }
}
