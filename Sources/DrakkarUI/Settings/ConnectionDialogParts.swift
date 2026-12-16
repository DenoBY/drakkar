import AppKit
import DrakkarCore

/// Sizes of the dialogs of Settings › Connections: Add connection 560 wide, a form 520, a list 480; rows of a form
/// a 76-point label column with `gap: 10px 12px`; the secret rows `minmax(0, 170px) 1fr auto`, `gap: 8px`; the
/// config 8 lines of 20 and a pasted key 4, `padding: 8px 10px`; reasons `padding: 8px 10px`.
enum ConnectionDialogMetrics {
    static let addWidth = Scale.length(560)
    static let formWidth = Scale.length(520)
    static let listWidth = Scale.length(480)
    static let inset: CGFloat = DesignTokens.Space.s16
    /// Room for the longest label, `Environment`.
    static let labelWidth = Scale.length(84)
    static let columnGap: CGFloat = DesignTokens.Space.s12
    static let rowGap: CGFloat = DesignTokens.Space.s10
    static let segmentsTop: CGFloat = DesignTokens.Space.s12
    static let textTop: CGFloat = DesignTokens.Space.s12
    static let formTop = Scale.length(14)
    static let areaTop: CGFloat = DesignTokens.Space.s10
    static let foundTop: CGFloat = DesignTokens.Space.s10
    static let foundGap: CGFloat = DesignTokens.Space.s2
    static let foundRowHeight = Scale.length(18)
    static let secretTop: CGFloat = DesignTokens.Space.s8
    static let secretNameWidth = Scale.length(170)
    static let secretGap: CGFloat = DesignTokens.Space.s8
    static let problemTop: CGFloat = DesignTokens.Space.s12
    static let testTop: CGFloat = DesignTokens.Space.s8
    static let hintGap: CGFloat = DesignTokens.Space.s4
    static let hintHeight: CGFloat = DesignTokens.Space.s16
    static let hintSize = DesignTokens.Text.hint.size
    static let lineHeight: CGFloat = DesignTokens.Space.s20
    static let areaPadding = NSSize(width: DesignTokens.Space.s10, height: DesignTokens.Space.s8)
    static let configLines = 8
    static let keyLines = 4
    static let keyGap: CGFloat = DesignTokens.Space.s4
    static let portWidth = Scale.length(72)
    static let pairGap: CGFloat = DesignTokens.Space.s8
    static let formKeyCut = 22
    static let wideKeyCut = 52
    static let keyMenuWidth = Scale.length(340)
    static let problemInsets = NSEdgeInsets(
        top: DesignTokens.Space.s8,
        left: DesignTokens.Space.s10,
        bottom: DesignTokens.Space.s8,
        right: DesignTokens.Space.s10
    )
    /// In the red box: between the reason and what to do, and over the button under them.
    static let fixGap: CGFloat = DesignTokens.Space.s2
    static let actionGap: CGFloat = DesignTokens.Space.s6
    static let listTop: CGFloat = DesignTokens.Space.s10
    static let listRowHeight = Scale.length(30)
    static let fingerprintTop: CGFloat = DesignTokens.Space.s10
    static let bottom: CGFloat = DesignTokens.Space.s4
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
            isLiteral: true,
            canReveal: isSecure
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

/// A reason in a dialog and what to do, with the button that helps under them, when there is one.
///
/// A short reason is the red box: the reason red on the error fill, what to do under it in body text. What a server
/// printed turns it into a ``GitErrorView``: the red line on the plain background and the output in a dark box.
final class ConnectionProblemBox: Surface {
    private let message = TextLabel("", font: Typography.row, color: Theme.Color.statusError).wraps()
    private let fix = TextLabel("", font: Typography.row, color: Theme.Color.textBody).wraps()
    private let printed = GitErrorView(program: "the server")
    private var action: ChromeButton?

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        addSubview(message)
        addSubview(fix)
        addSubview(printed)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// True while a server's output shows, which takes the box's red away.
    private var showsOutput: Bool { !printed.isHidden }

    /// Shows the reason and what to do; a server's output and a button under them when given.
    func show(message: String, fix: String, output: String = "", action: ChromeButton? = nil) {
        self.message.stringValue = message
        self.fix.stringValue = fix
        self.fix.isHidden = fix.isEmpty
        printed.show(message, fix: fix, output: output.isEmpty ? [] : output.components(separatedBy: "\n"))
        printed.isHidden = output.isEmpty
        self.message.isHidden = showsOutput
        if showsOutput { self.fix.isHidden = true }
        background = showsOutput ? nil : Theme.Color.statusErrorFill
        border = showsOutput ? nil : Theme.Color.statusError
        if self.action !== action {
            self.action?.removeFromSuperview()
            self.action = action
            if let action { addSubview(action) }
        }
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        arrange(width: width, apply: false)
    }

    override package func layout() {
        super.layout()
        arrange(width: bounds.width, apply: true)
    }

    @discardableResult
    private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
        let insets = showsOutput ? NSEdgeInsetsZero : ConnectionDialogMetrics.problemInsets
        let inner = width - insets.left - insets.right
        var y = insets.top
        if showsOutput {
            let height = printed.height(forWidth: inner)
            if apply { printed.frame = NSRect(x: insets.left, y: y, width: inner, height: height) }
            y += height
        } else {
            for label in [message, fix] where !label.isHidden {
                if label === fix { y += ConnectionDialogMetrics.fixGap }
                let height = label.fittingHeight(width: inner)
                if apply { label.frame = NSRect(x: insets.left, y: y, width: inner, height: height) }
                y += height
            }
        }
        if let action {
            y += ConnectionDialogMetrics.actionGap
            let size = action.intrinsicContentSize
            if apply {
                action.frame = NSRect(x: insets.left, y: y, width: size.width, height: Metrics.dialogButtonHeight)
            }
            y += Metrics.dialogButtonHeight
        }
        return y + insets.bottom
    }
}

/// The test row of Add connection: `Test connection` on the labels' left edge, what the test found beside it, a dot
/// and a caption, and a failure's box under it.
final class ConnectionTestRowView: FlippedView {
    /// Runs on `Test connection`.
    var onTest: (() -> Void)?
    private let link = ChromeButton("Test connection", style: .link)
    private let dot = StatusDotView(.hidden, diameter: Metrics.dotMedium)
    private let words = TextLabel("", font: DesignTokens.Text.caption.nsFont, color: Theme.Color.textBody)
    private let box = ConnectionProblemBox()
    /// Whether what is typed is enough to test: the link is grey until it is.
    var isReady = false {
        didSet { updateLink() }
    }
    private var isRunning = false

    init() {
        super.init(frame: .zero)
        link.onPress = { [weak self] in self?.onTest?() }
        link.setAccessibilityLabel("Test connection")
        words.setAccessibilityIdentifier("connection.test.result")
        box.isHidden = true
        [link, dot, words, box].forEach(addSubview)
        updateLink()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows what the test found, `nil` before any test.
    ///
    /// - Parameters:
    ///   - state: The test's state.
    ///   - passed: The words of a test that got through.
    ///   - action: The button of the failure's box, such as Trust.
    func show(_ state: ConnectionTestState?, passed: String = "", action: ChromeButton? = nil) {
        isRunning = state == .running
        link.title = state == nil ? "Test connection" : "Test again"
        link.setAccessibilityLabel(link.title)
        dot.pulses = isRunning
        switch state {
        case nil:
            dot.style = .hidden
            words.stringValue = ""
        case .running:
            dot.style = .working
            words.stringValue = "Connecting…"
            words.textColor = Theme.Color.textBody.nsColor
        case .passed(let pass):
            dot.style = pass == .needsSignIn ? .quiet : .done
            words.stringValue = passed
            words.textColor = Theme.Color.textBody.nsColor
        case .failed(let failure):
            dot.style = .error
            words.stringValue = failure.short
            words.textColor = Theme.Color.statusError.nsColor
        }
        words.toolTip = words.stringValue.isEmpty ? nil : words.stringValue
        if case .failed(let failure) = state {
            box.show(message: failure.detail, fix: failure.fix, output: failure.output, action: action)
            box.isHidden = false
        } else {
            box.isHidden = true
        }
        updateLink()
        needsLayout = true
    }

    /// The words beside the link, for tests.
    var result: String { words.stringValue }

    private func updateLink() {
        link.isEnabled = isReady && !isRunning
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        arrange(width: width, apply: false)
    }

    override package func layout() {
        super.layout()
        arrange(width: bounds.width, apply: true)
    }

    @discardableResult
    private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
        let control = DesignTokens.Size.control
        if apply {
            let linkWidth = ceil(link.intrinsicContentSize.width)
            link.frame = NSRect(x: 0, y: 0, width: linkWidth, height: control)
            var x = linkWidth + DesignTokens.Space.s8
            let side = Metrics.dotMedium
            dot.frame = NSRect(x: x, y: (control - side) / 2, width: side, height: side)
            x += side + DesignTokens.Space.s6
            let height = words.fittingSize.height
            words.frame = NSRect(x: x, y: (control - height) / 2, width: max(0, width - x), height: height)
        }
        guard !box.isHidden else { return control }
        let height = box.height(forWidth: width)
        if apply { box.frame = NSRect(x: 0, y: control + DesignTokens.Space.s8, width: width, height: height) }
        return control + DesignTokens.Space.s8 + height
    }
}

/// A `${NAME}` with the field of its value.
final class ConnectionSecretValueRow: FlippedView {
    let secret: String
    let box: FieldBox
    private let name: TextLabel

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
        [name, box].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        typealias Dims = ConnectionDialogMetrics
        let height = bounds.height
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
            width: max(0, bounds.width - fieldX),
            height: height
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
