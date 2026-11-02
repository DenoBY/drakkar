import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Message field of the Merge dialog: a title box `padding: 7px 10px` with 19-point
/// lines, a body box at least 104 tall, `gap: 6px`.
enum MergeMessageMetrics {
    /// The space above the block, so a Rebase, which has no field, leaves none.
    static let top = Scale.length(12)
    static let labelHeight = Scale.length(18)
    static let gap = Scale.length(6)
    static let lineHeight = Scale.length(19)
    static let inset = Scale.size(width: 10, height: 7)
    static let titleHeight = Scale.length(35)
    static let bodyHeight = Scale.length(104)
}

/// The Message of the Merge dialog: the commit's title and its body, edited apart and handed on joined
/// by a blank line, as git keeps them.
final class MergeMessageEditor: FlippedView, DialogBody, NSTextViewDelegate {
    /// The message after each edit.
    var onChange: ((String) -> Void)?
    private let label = TextLabel("Message", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let purpose = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let title = FieldBox(font: ReviewType.mono12)
    private let bodyBox = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.sm
    )
    private let bodyScroll = ChromeScrollView()
    private let bodyView = NSTextView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        purpose.alignment = .right
        title.field.setAccessibilityLabel("Message title")
        title.field.target = self
        title.field.action = #selector(titleChanged)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(titleChanged),
            name: NSControl.textDidChangeNotification,
            object: title.field
        )
        setUpBody()
        bodyBox.addSubview(bodyScroll)
        [label, purpose, title, bodyBox].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setUpBody() {
        let font = ReviewType.mono12
        bodyView.font = font
        bodyView.textColor = Theme.Color.textPrimary.nsColor
        bodyView.insertionPointColor = Theme.Color.textPrimary.nsColor
        bodyView.drawsBackground = false
        bodyView.isRichText = false
        bodyView.allowsUndo = true
        bodyView.isAutomaticQuoteSubstitutionEnabled = false
        bodyView.isAutomaticDashSubstitutionEnabled = false
        bodyView.textContainerInset = .zero
        bodyView.textContainer?.lineFragmentPadding = 0
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = MergeMessageMetrics.lineHeight
        paragraph.maximumLineHeight = MergeMessageMetrics.lineHeight
        bodyView.defaultParagraphStyle = paragraph
        bodyView.typingAttributes = [
            .font: font, .foregroundColor: Theme.Color.textPrimary.nsColor, .paragraphStyle: paragraph,
        ]
        bodyView.setAccessibilityLabel("Message body")
        bodyView.isVerticallyResizable = true
        bodyView.autoresizingMask = [.width]
        bodyView.textContainer?.widthTracksTextView = true
        bodyView.delegate = self
        bodyScroll.drawsBackground = false
        bodyScroll.hasVerticalScroller = true
        bodyScroll.scrollerRoom = .always
        let inset = MergeMessageMetrics.inset
        let border = bodyBox.borderWidth
        bodyScroll.clipInsets = NSEdgeInsets(
            top: inset.height - border,
            left: inset.width - border,
            bottom: inset.height - border,
            right: 0
        )
        bodyScroll.documentView = bodyView
    }

    /// Shows `message`, its first line as the title and the rest as the body.
    ///
    /// - Parameters:
    ///   - message: The whole commit message.
    ///   - purpose: What it is for, on the right of the label: `for the merge commit`.
    func show(_ message: String, purpose: String) {
        self.purpose.stringValue = purpose
        let parts = Self.split(message)
        title.field.stringValue = parts.title
        bodyView.string = parts.body
        bodyView.textStorage?.setAttributes(
            bodyView.typingAttributes,
            range: NSRange(location: 0, length: (parts.body as NSString).length)
        )
    }

    /// The title and the body of a commit message; the blank line between them belongs to neither.
    static func split(_ message: String) -> (title: String, body: String) {
        guard let newline = message.firstIndex(of: "\n") else { return (message, "") }
        let title = String(message[..<newline])
        let rest = message[message.index(after: newline)...].drop { $0 == "\n" }
        return (title, String(rest))
    }

    /// The message git gets: the title, a blank line, the body.
    static func join(title: String, body: String) -> String {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? title : title + "\n\n" + body
    }

    private var message: String {
        Self.join(title: title.field.stringValue, body: bodyView.string)
    }

    @objc private func titleChanged() {
        onChange?(message)
    }

    func textDidChange(_ notification: Notification) {
        onChange?(message)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard !isHidden else { return 0 }
        typealias Dims = MergeMessageMetrics
        return Dims.top + Dims.labelHeight + Dims.gap + Dims.titleHeight + Dims.gap + Dims.bodyHeight
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeMessageMetrics
        let width = bounds.width
        var y = Dims.top
        place(label, x: 0, top: y, height: Dims.labelHeight, width: label.fittingWidth)
        let purposeWidth = purpose.fittingWidth
        place(purpose, x: width - purposeWidth, top: y, height: Dims.labelHeight, width: purposeWidth)
        y += Dims.labelHeight + Dims.gap
        title.frame = NSRect(x: 0, y: y, width: width, height: Dims.titleHeight)
        y += Dims.titleHeight + Dims.gap
        bodyBox.frame = NSRect(x: 0, y: y, width: width, height: Dims.bodyHeight)
        // The scroller lies at the box's edge, inside its border; the clip view keeps the text at the padding.
        bodyScroll.frame = bodyBox.bounds.insetBy(dx: bodyBox.borderWidth, dy: bodyBox.borderWidth)
        bodyView.frame.size.width = bodyScroll.contentSize.width
    }
}
