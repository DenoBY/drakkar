import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of What's new: as wide as a notice, `padding: 8px 12px 10px; gap: 8px`, 8 over the notice it opened from.
private enum WhatsNewMetrics {
    static let width = Metrics.noticeWidth
    static let paddingTop = DesignTokens.Space.s8
    static let paddingSide = DesignTokens.Space.s12
    static let paddingBottom = DesignTokens.Space.s10
    static let gap = DesignTokens.Space.s8
    static let titleHeight: CGFloat = DesignTokens.Size.s22
    static let anchorGap = DesignTokens.Space.s8
    static let escape: UInt16 = 53
}

/// What's new of an update's notice, over the notice.
///
/// The release's notes as the update window shows them, and the date with All releases. A click outside it and Esc
/// close it.
final class WhatsNewPopover: Surface, OverlayMenu {
    private let title: TextLabel
    private let notes: ReleaseNotesView
    private let meta: LinkedLine
    private weak var host: OverlayHost?

    init(_ offer: UpdateOffer) {
        title = TextLabel(
            "What’s new in \(offer.version)",
            style: DesignTokens.Text.bodyStrong,
            color: Theme.Color.textPrimary
        )
        notes = ReleaseNotesView(offer.notes)
        meta = releaseMetaLine(offer, size: false)
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        [title, notes, meta].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.popover)
        setAccessibilityLabel(title.stringValue)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the popover over `anchor`, its right edge on the anchor's.
    ///
    /// - Parameters:
    ///   - window: The window to show it in.
    ///   - anchor: The notice it opened from, in window coordinates.
    func show(in window: NSWindow, over anchor: NSRect) {
        guard let host = OverlayHost.of(window) else { return }
        host.dismissMenus()
        self.host = host
        let rect = host.convert(anchor, from: nil)
        let width = WhatsNewMetrics.width
        let height = fittingHeight(width: width)
        let margin = DesignTokens.Space.s8
        let x = max(margin, min(rect.maxX - width, host.bounds.width - width - margin))
        let y = max(margin, rect.minY - WhatsNewMetrics.anchorGap - height)
        frame = NSRect(x: x, y: y, width: width, height: height)
        host.present(self, scrim: false, dismissOnOutsideClick: { [weak self] in self?.close() }, focus: self)
    }

    func close() {
        guard let host else { return }
        self.host = nil
        host.dismiss(self)
    }

    private func fittingHeight(width: CGFloat) -> CGFloat {
        typealias Dims = WhatsNewMetrics
        let inner = width - 2 * Dims.paddingSide
        return Dims.paddingTop + Dims.titleHeight + Dims.gap + notes.height(forWidth: inner) + Dims.gap
            + meta.fittingSize.height + Dims.paddingBottom
    }

    override package func layout() {
        super.layout()
        typealias Dims = WhatsNewMetrics
        let inner = bounds.width - 2 * Dims.paddingSide
        var y = Dims.paddingTop
        place(title, x: Dims.paddingSide, top: y, height: Dims.titleHeight, width: inner)
        y += Dims.titleHeight + Dims.gap
        let notesHeight = notes.height(forWidth: inner)
        notes.frame = NSRect(x: Dims.paddingSide, y: y, width: inner, height: notesHeight)
        y += notesHeight + Dims.gap
        meta.frame = NSRect(x: Dims.paddingSide, y: y, width: inner, height: meta.fittingSize.height)
    }

    // MARK: - Keys

    override package var acceptsFirstResponder: Bool { true }

    override package func cancelOperation(_ sender: Any?) {
        close()
    }

    // Esc does not become `cancelOperation` in an app that is not active.
    override package func keyDown(with event: NSEvent) {
        if event.keyCode == WhatsNewMetrics.escape { close() } else { super.keyDown(with: event) }
    }
}
