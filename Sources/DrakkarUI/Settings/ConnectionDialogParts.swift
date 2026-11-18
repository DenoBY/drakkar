import AppKit
import DrakkarCore

/// Sizes of the dialogs of Settings › Connections: Add connection 560 wide, a form 520, a list 480; rows of a form
/// a 76-point label column with `gap: 10px 12px`; the secret rows `minmax(0, 170px) 1fr auto`, `gap: 8px`; the
/// config 8 lines of 20 and a pasted key 4, `padding: 8px 10px`; reasons `padding: 8px 10px`.
enum ConnectionDialogMetrics {
    static let addWidth = Scale.length(560)
    static let formWidth = Scale.length(520)
    static let listWidth = Scale.length(480)
    static let inset = Scale.length(16)
    static let labelWidth = Scale.length(76)
    static let columnGap = Scale.length(12)
    static let rowGap = Scale.length(10)
    static let segmentsTop = Scale.length(12)
    static let textTop = Scale.length(12)
    static let formTop = Scale.length(14)
    static let areaTop = Scale.length(10)
    static let foundTop = Scale.length(10)
    static let foundGap = Scale.length(2)
    static let foundRowHeight = Scale.length(18)
    static let secretTop = Scale.length(8)
    static let secretNameWidth = Scale.length(170)
    static let secretGap = Scale.length(8)
    static let problemTop = Scale.length(12)
    static let hintGap = Scale.length(4)
    static let hintHeight = Scale.length(16)
    static let hintSize = Scale.font(11.5)
    static let lineHeight = Scale.length(20)
    static let areaPadding = NSSize(width: Scale.length(10), height: Scale.length(8))
    static let configLines = 8
    static let keyLines = 4
    static let keyGap = Scale.length(4)
    static let portWidth = Scale.length(72)
    static let pairGap = Scale.length(8)
    static let formKeyCut = 22
    static let wideKeyCut = 52
    static let keyMenuWidth = Scale.length(340)
    static let problemInsets = NSEdgeInsets(
        top: Scale.length(8),
        left: Scale.length(10),
        bottom: Scale.length(8),
        right: Scale.length(10)
    )
    static let listTop = Scale.length(10)
    static let listRowHeight = Scale.length(30)
    static let fingerprintTop = Scale.length(10)
    static let bottom = Scale.length(4)
}

extension FieldBox {
    /// A field of a Connections form: mono for what is typed exactly, hidden for a value; macOS changes nothing
    /// typed in it.
    static func connectionField(
        text: String = "",
        placeholder: String,
        mono: Bool = false,
        isSecure: Bool = false,
        label: String
    ) -> FieldBox {
        let box = FieldBox(
            text: text,
            placeholder: placeholder,
            font: mono ? DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size) : Typography.row,
            padding: DesignTokens.Space.s8,
            isSecure: isSecure,
            isLiteral: true
        )
        box.field.setAccessibilityLabel(label)
        return box
    }
}

/// A multi-line field of code: the config or a pasted key, wrapping nothing, its border accent while typed in.
final class ConnectionTextArea: Surface, NSTextViewDelegate {
    /// Runs after each change of the text.
    var onChange: (() -> Void)?
    /// Runs on Esc, which the text view would otherwise keep.
    var onCancel: (() -> Void)?
    /// The text view, which takes the keyboard.
    let textView = ConnectionTextView()
    private let scroll = ChromeScrollView()
    private let placeholder: TextLabel
    private let lines: Int

    /// Creates a field `lines` tall holding `text`, with `placeholder` while it is empty.
    init(text: String, placeholder: String, lines: Int, label: String) {
        self.lines = lines
        self.placeholder = TextLabel(placeholder, font: Self.font, color: Theme.Color.textFaint).wraps()
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        textView.font = Self.font
        textView.textColor = Theme.Color.textTerminal.nsColor
        textView.insertionPointColor = Theme.Color.textPrimary.nsColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: Self.unbounded, height: Self.unbounded)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(
            width: Self.unbounded,
            height: Self.unbounded
        )
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = ConnectionDialogMetrics.lineHeight
        paragraph.maximumLineHeight = ConnectionDialogMetrics.lineHeight
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes[.paragraphStyle] = paragraph
        textView.typingAttributes[.foregroundColor] = Theme.Color.textTerminal.nsColor
        textView.typingAttributes[.font] = Self.font
        textView.string = text
        textView.textStorage?.addAttribute(
            .paragraphStyle,
            value: paragraph,
            range: NSRange(location: 0, length: (text as NSString).length)
        )
        textView.setAccessibilityLabel(label)
        textView.delegate = self
        textView.onFocus = { [weak self] isFocused in
            self?.border = isFocused ? Theme.Color.accent : Theme.Color.borderControl
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.documentView = textView
        addSubview(scroll)
        addSubview(self.placeholder)
        self.placeholder.isHidden = !text.isEmpty
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static var font: NSFont { DesignTokens.Text.code.nsFont }
    /// As far as lines may run: past what Auto Layout takes, AppKit complains.
    private static let unbounded: CGFloat = 100_000

    /// What is typed.
    var text: String { textView.string }

    /// The height of the field, whatever its width.
    var height: CGFloat {
        CGFloat(lines) * ConnectionDialogMetrics.lineHeight + ConnectionDialogMetrics.areaPadding.height * 2 + 2
    }

    override package func layout() {
        super.layout()
        let padding = ConnectionDialogMetrics.areaPadding
        let inner = bounds.insetBy(dx: padding.width, dy: padding.height)
        scroll.frame = inner
        placeholder.frame = inner
        if textView.frame.width < inner.width {
            textView.setFrameSize(NSSize(width: inner.width, height: max(textView.frame.height, inner.height)))
        }
    }

    override package func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(textView)
    }

    func textDidChange(_ notification: Notification) {
        placeholder.isHidden = !textView.string.isEmpty
        onChange?()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        case #selector(NSResponder.insertTab(_:)):
            window?.selectNextKeyView(nil)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            window?.selectPreviousKeyView(nil)
            return true
        default:
            return false
        }
    }
}

/// The text view of ``ConnectionTextArea``, which says when it takes and leaves the keyboard.
final class ConnectionTextView: NSTextView {
    var onFocus: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus?(true) }
        return took
    }

    override func resignFirstResponder() -> Bool {
        let left = super.resignFirstResponder()
        if left { onFocus?(false) }
        return left
    }
}

/// A reason in a dialog: red on the error fill, what to do under it in body text.
final class ConnectionProblemBox: Surface {
    private let message = TextLabel("", font: Typography.row, color: Theme.Color.statusError).wraps()
    private let fix = TextLabel("", font: Typography.row, color: Theme.Color.textBody).wraps()

    init() {
        super.init(
            background: Theme.Color.statusErrorFill,
            border: Theme.Color.statusError,
            cornerRadius: DesignTokens.Radius.sm
        )
        addSubview(message)
        addSubview(fix)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the reason and what to do.
    func show(message: String, fix: String) {
        self.message.stringValue = message
        self.fix.stringValue = fix
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let insets = ConnectionDialogMetrics.problemInsets
        let inner = width - insets.left - insets.right
        return message.fittingHeight(width: inner) + fix.fittingHeight(width: inner) + insets.top + insets.bottom
    }

    override package func layout() {
        super.layout()
        let insets = ConnectionDialogMetrics.problemInsets
        let inner = bounds.width - insets.left - insets.right
        let top = message.fittingHeight(width: inner)
        message.frame = NSRect(x: insets.left, y: insets.top, width: inner, height: top)
        fix.frame = NSRect(
            x: insets.left,
            y: insets.top + top,
            width: inner,
            height: fix.fittingHeight(width: inner)
        )
    }
}

/// A `${NAME}` with the field of its value and `stored in Keychain`.
final class ConnectionSecretValueRow: FlippedView {
    let secret: String
    let box: FieldBox
    private let name: TextLabel
    private let note = TextLabel(
        "stored in Keychain",
        font: DesignTokens.Text.caption.resized(to: ConnectionDialogMetrics.hintSize),
        color: Theme.Color.textMuted
    )

    /// Creates the row of `secret`.
    init(secret: String, value: String = "", placeholder: String = "Value") {
        self.secret = secret
        name = TextLabel(
            secret,
            font: DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size),
            color: Theme.Color.textTerminal
        )
        box = FieldBox.connectionField(
            text: value,
            placeholder: placeholder,
            mono: true,
            isSecure: true,
            label: "Value of \(secret)"
        )
        super.init(frame: .zero)
        [name, box, note].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        typealias Dims = ConnectionDialogMetrics
        let height = bounds.height
        let noteWidth = note.fittingWidth
        name.frame = NSRect(
            x: 0,
            y: (height - name.fittingSize.height) / 2,
            width: Dims.secretNameWidth,
            height: name.fittingSize.height
        )
        let fieldX = Dims.secretNameWidth + Dims.secretGap
        box.frame = NSRect(
            x: fieldX,
            y: 0,
            width: max(0, bounds.width - fieldX - Dims.secretGap - noteWidth),
            height: height
        )
        note.frame = NSRect(
            x: bounds.width - noteWidth,
            y: (height - note.fittingSize.height) / 2,
            width: noteWidth,
            height: note.fittingSize.height
        )
    }
}

/// What Add connection found in the JSON: `tracker  URL  https://tracker.example/mcp`.
final class ConnectionFoundRow: FlippedView {
    private let name: TextLabel
    private let kind: TextLabel
    private let address: TextLabel

    /// Creates the row of `connection`.
    init(_ connection: Connection) {
        name = TextLabel(
            connection.name,
            font: .systemFont(ofSize: Typography.row.pointSize, weight: .medium),
            color: Theme.Color.textPrimary
        )
        let (how, line) = Self.words(of: connection)
        kind = TextLabel(how, font: Typography.row, color: Theme.Color.textMuted)
        address = TextLabel(
            line,
            font: DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size),
            color: Theme.Color.textBody
        )
        super.init(frame: .zero)
        [name, kind, address].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func words(of connection: Connection) -> (String, String) {
        switch connection.kind {
        case .mcpHTTP(let server): ("URL", server.url)
        case .mcpStdio(let server): ("command", ([server.command] + server.args).joined(separator: " "))
        case .ssh, .secret: ("", "")
        }
    }

    override package func layout() {
        super.layout()
        let gap = DesignTokens.Space.s8
        var x: CGFloat = 0
        for label in [name, kind, address] {
            let width = label === address ? max(0, bounds.width - x) : label.fittingWidth
            label.frame = NSRect(
                x: x,
                y: (bounds.height - label.fittingSize.height) / 2,
                width: width,
                height: label.fittingSize.height
            )
            x += width + gap
        }
    }
}

/// A fingerprint in a mono block, with `Was` or `Now` over it when the key changed.
final class ConnectionFingerprint: Surface, DialogBody {
    private let title: TextLabel?
    private let value: TextLabel

    /// Creates the block.
    init(title: String?, value: String) {
        self.title = title.map { TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted) }
        self.value = TextLabel(
            value,
            font: DesignTokens.Text.monoSmall.resized(to: ConnectionDialogMetrics.hintSize),
            color: Theme.Color.textPrimary
        )
        .wraps()
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        if let label = self.title { addSubview(label) }
        addSubview(self.value)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let insets = ConnectionDialogMetrics.problemInsets
        let inner = width - insets.left - insets.right
        return (title?.fittingHeight(width: inner) ?? 0) + value.fittingHeight(width: inner) + insets.top
            + insets.bottom
    }

    override package func layout() {
        super.layout()
        let insets = ConnectionDialogMetrics.problemInsets
        let inner = bounds.width - insets.left - insets.right
        var y = insets.top
        if let title {
            let height = title.fittingHeight(width: inner)
            title.frame = NSRect(x: insets.left, y: y, width: inner, height: height)
            y += height
        }
        value.frame = NSRect(x: insets.left, y: y, width: inner, height: value.fittingHeight(width: inner))
    }
}

/// A list of names, each on a row under a divider: the automations a deletion stops.
final class ConnectionNamesList: FlippedView, DialogBody {
    private var rows: [Surface] = []

    /// Creates the list of `names`, each with its muted detail at the right when `details` gives one.
    init(names: [String], details: [String] = []) {
        super.init(frame: .zero)
        for (index, name) in names.enumerated() {
            let row = Surface()
            row.dividers = [.top]
            row.addSubview(TextLabel(name, font: Typography.row, color: Theme.Color.textPrimary))
            if details.indices.contains(index) {
                let detail = TextLabel(details[index], font: Typography.row, color: Theme.Color.textMuted)
                detail.alignment = .right
                row.addSubview(detail)
            }
            addSubview(row)
            rows.append(row)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        CGFloat(rows.count) * ConnectionDialogMetrics.listRowHeight
    }

    override package func layout() {
        super.layout()
        for (index, row) in rows.enumerated() {
            let height = ConnectionDialogMetrics.listRowHeight
            row.frame = NSRect(x: 0, y: CGFloat(index) * height, width: bounds.width, height: height)
            let labels = row.subviews.compactMap { $0 as? TextLabel }
            guard let name = labels.first else { continue }
            guard let detail = labels.dropFirst().first else {
                row.place(name, x: 0, height: height, width: bounds.width)
                continue
            }
            let detailWidth = min(ceil(detail.fittingSize.width), bounds.width / 2)
            let gap = DesignTokens.Space.s8
            row.place(name, x: 0, height: height, width: bounds.width - detailWidth - gap)
            row.place(detail, x: bounds.width - detailWidth, height: height, width: detailWidth)
        }
    }
}
