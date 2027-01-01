import AppKit
import DrakkarCore
import DrakkarState

final class ReviewAheadHint: FlippedView {
    var onShow: (() -> Void)?
    private let lead = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
    private let detail = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted).wraps()
    private let button = ChromeButton("Show its changes", style: .secondary)

    init() {
        super.init(frame: .zero)
        [lead, detail].forEach { $0.alignment = .center }
        button.onPress = { [weak self] in self?.onShow?() }
        [lead, detail, button].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ hint: ReviewAheadOfCopy) {
        lead.stringValue = hint.title
        detail.stringValue = hint.detail
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        lead.fittingHeight(width: width) + DesignTokens.Space.s2 + detail.fittingHeight(width: width)
            + DesignTokens.Space.s12 + button.intrinsicContentSize.height
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        lead.frame = NSRect(x: 0, y: 0, width: width, height: lead.fittingHeight(width: width))
        detail.frame = NSRect(
            x: 0,
            y: lead.frame.maxY + DesignTokens.Space.s2,
            width: width,
            height: detail.fittingHeight(width: width)
        )
        let size = button.intrinsicContentSize
        button.frame = NSRect(
            x: (width - size.width) / 2,
            y: detail.frame.maxY + DesignTokens.Space.s12,
            width: size.width,
            height: size.height
        )
    }
}
