import AppKit
import DrakkarCore

/// Words in the middle of a viewer in place of the file, as the picture viewer shows them: why it is not shown, and a
/// mono line under them with the detail.
final class ViewerWords: FlippedView {
    private let message = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    private let detail = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    override init(frame: NSRect) {
        super.init(frame: frame)
        message.alignment = .center
        detail.alignment = .center
        [message, detail].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `sentence`, and `detail` under it when there is one.
    func show(_ sentence: String, detail: String?) {
        message.stringValue = sentence
        self.detail.stringValue = detail ?? ""
        self.detail.isHidden = detail == nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let title = Dims.emptyTitleHeight
        let total = title + (detail.isHidden ? 0 : Dims.viewerDetailGap + Dims.viewerDetailHeight)
        let top = ((bounds.height - total) / 2).rounded()
        let inset = Dims.viewerMargin
        let width = max(0, bounds.width - inset * 2)
        message.frame = NSRect(x: inset, y: top, width: width, height: title)
        detail.frame = NSRect(
            x: inset,
            y: top + title + Dims.viewerDetailGap,
            width: width,
            height: Dims.viewerDetailHeight
        )
    }
}
