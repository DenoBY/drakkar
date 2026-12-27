import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the Ask panel: header `padding: 0 8px 0 6px`, its title 28 tall with `padding: 0 8px`, the messages
/// `padding: 12px 14px 14px` 14 apart, the field's area `padding: 10px 12px 8px` with 6 between its rows, a chip 22
/// tall with a 13-point file icon.
enum AskMetrics {
    static let headerLeft: CGFloat = DesignTokens.Space.s6
    static let headerRight: CGFloat = DesignTokens.Space.s8
    static let headerGap: CGFloat = DesignTokens.Space.s2
    static let titleHeight: CGFloat = DesignTokens.Size.s28
    static let titlePadding: CGFloat = DesignTokens.Space.s8
    static let titleGap: CGFloat = DesignTokens.Space.s6
    static let chevron: CGFloat = 10
    static let plusButton: CGFloat = DesignTokens.Size.s24
    static let plusIcon: CGFloat = 14
    static let messagesSide: CGFloat = DesignTokens.Space.s14
    static let messagesBottom: CGFloat = DesignTokens.Space.s14
    static let messageGap: CGFloat = DesignTokens.Space.s14
    static let liveGap: CGFloat = DesignTokens.Space.s8
    static let liveHeight = CGFloat(DesignTokens.Text.small.lineHeight)
    static let inputPadding = NSEdgeInsets(
        top: DesignTokens.Space.s10,
        left: DesignTokens.Space.s12,
        bottom: DesignTokens.Space.s8,
        right: DesignTokens.Space.s12
    )
    static let inputGap: CGFloat = DesignTokens.Space.s6
    static let fieldHeight = Scale.length(64)
    static let fieldLine = CGFloat(DesignTokens.Text.body.lineHeight)
    static let pickHeight: CGFloat = DesignTokens.Size.s24
    static let pickPadding: CGFloat = DesignTokens.Space.s8
    static let pickGap: CGFloat = DesignTokens.Space.s4
    static let labelInset: CGFloat = DesignTokens.Space.s2
    static let pickMenuWidth = Scale.length(200)
    static let chipHeight: CGFloat = DesignTokens.Size.s22
    static let chipPadding: CGFloat = DesignTokens.Space.s4
    static let chipGap: CGFloat = DesignTokens.Space.s6
    static let chipIcon: CGFloat = 13
    static let chipRemove: CGFloat = 16
    static let chipRemoveIcon: CGFloat = 10
    static let chipDash: [NSNumber] = [3, 2]
    static let emptyTextWidth = Scale.length(290)
    /// The menu of `⌄` lines up with the header's title and ends this far from the panel's right edge.
    static let menuInset: CGFloat = DesignTokens.Space.s14
}

/// The header's title, `Who clears _attached…? ⌄`: a click opens the list of the copy's conversations; without a
/// conversation, the caps `ASK`, which opens the list too while the copy has any.
package final class AskTitleButton: Surface {
    var onPress: (() -> Void)?
    /// Highlighted while its menu is open.
    var isOn = false {
        didSet { updateFill() }
    }
    private let label = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let caps = TextLabel(
        AskPanelText.newTitle,
        style: DesignTokens.Text.labelCaps,
        color: Theme.Color.textMuted
    )
    private let chevron = IconView(.chevronDown, size: AskMetrics.chevron, color: Theme.Color.textMuted)
    private var hovering = false {
        didSet { updateFill() }
    }
    private var tracking: NSTrackingArea?

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        [label, caps, chevron].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the title of a conversation, or the caps of a new one; `opens` tells whether a click opens the list.
    func show(title: String?, opens: Bool) {
        label.isHidden = title == nil
        caps.isHidden = title != nil
        chevron.isHidden = !opens
        label.stringValue = title ?? ""
        showsPointingHand = opens
        if !opens { hovering = false }
        setAccessibilityLabel(title ?? AskPanelText.newTitle)
        needsLayout = true
    }

    /// The width the title asks for, chevron and padding included.
    var fittingWidth: CGFloat {
        let text = label.isHidden ? caps.fittingWidth : label.fittingWidth
        let chevronWidth = chevron.isHidden ? 0 : AskMetrics.titleGap + AskMetrics.chevron
        return AskMetrics.titlePadding * 2 + text + chevronWidth
    }

    private var opens: Bool { !chevron.isHidden }

    private func updateFill() {
        background = isOn || (hovering && opens) ? Theme.Color.surfaceSelected : nil
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        let chevronWidth = chevron.isHidden ? 0 : AskMetrics.titleGap + AskMetrics.chevron
        let text = label.isHidden ? caps : label
        let width = min(text.fittingWidth, max(0, bounds.width - AskMetrics.titlePadding * 2 - chevronWidth))
        place(text, x: AskMetrics.titlePadding, height: height, width: width)
        chevron.frame = NSRect(
            x: AskMetrics.titlePadding + width + AskMetrics.titleGap,
            y: (height - AskMetrics.chevron) / 2,
            width: AskMetrics.chevron,
            height: AskMetrics.chevron
        )
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override package func mouseEntered(with event: NSEvent) {
        hovering = opens
    }

    override package func mouseExited(with event: NSEvent) {
        hovering = false
    }

    override package func mouseDown(with event: NSEvent) {
        guard opens else { return }
        onPress?()
    }

    override package func accessibilityPerformPress() -> Bool {
        guard opens, let onPress else { return false }
        onPress()
        return true
    }
}

/// A file's type icon drawn at the chip's size, smaller than a tree row's slot.
package final class AskFileIcon: NSView {
    var path = "" {
        didSet { if path != oldValue { needsDisplay = true } }
    }

    override package var isFlipped: Bool { true }

    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    override package func draw(_ dirtyRect: NSRect) {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let scale = window?.backingScaleFactor ?? 2
        if let type = FileType.of(name), let image = FileIcon.image(type, scale: scale) {
            image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            IconView.draw(.file, color: Theme.Color.textMuted, in: bounds)
        }
    }
}

/// The live chip over the field, `Selection · conn.py:52–53 ×`: the code selected now.
///
/// The next question goes with it; its outline is dashed, as it is not sent yet. Its × leaves the selection out of
/// the question.
package final class AskLiveChip: Surface {
    var onDismiss: (() -> Void)?
    private let icon = AskFileIcon()
    private let lead = TextLabel(AskPanelText.selection, style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let placeLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
    private let remove = ChromeButton(icon: .close, style: .toolbar)
    private let dashes = CAShapeLayer()

    init() {
        super.init(cornerRadius: DesignTokens.Radius.xs)
        remove.iconSize = AskMetrics.chipRemoveIcon
        remove.toolTip = "Not for this question"
        remove.setAccessibilityLabel("Not for this question")
        remove.onPress = { [weak self] in self?.onDismiss?() }
        dashes.fillColor = nil
        dashes.lineWidth = Metrics.borderWidth
        dashes.lineDashPattern = AskMetrics.chipDash
        layer?.addSublayer(dashes)
        [icon, lead, placeLabel, remove].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `code`: `Selection ·` and its lines, or a whole file by its name.
    func show(_ code: AskCode) {
        toolTip = AskPanelText.liveToolTip(of: code)
        let label = AskPanelText.place(of: code.chip)
        let leads = AskPanelText.liveLead(of: code) != nil
        guard placeLabel.stringValue != label || lead.isHidden == leads || icon.path != code.path else { return }
        placeLabel.stringValue = label
        lead.isHidden = !leads
        icon.path = code.path
        setAccessibilityLabel("\(leads ? AskPanelText.selection + " " : "")\(label)")
        needsLayout = true
    }

    var fittingWidth: CGFloat {
        let gap = AskMetrics.chipGap
        let leadWidth = lead.isHidden ? 0 : lead.fittingWidth + gap
        return AskMetrics.chipPadding + AskMetrics.chipIcon + gap + leadWidth + placeLabel.fittingWidth
            + AskMetrics.chipRemove
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        var x = AskMetrics.chipPadding
        icon.frame = NSRect(
            x: x,
            y: (height - AskMetrics.chipIcon) / 2,
            width: AskMetrics.chipIcon,
            height: AskMetrics.chipIcon
        )
        x += AskMetrics.chipIcon + AskMetrics.chipGap
        if !lead.isHidden {
            place(lead, x: x, height: height, width: lead.fittingWidth)
            x += lead.fittingWidth + AskMetrics.chipGap
        }
        let removeX = bounds.width - AskMetrics.chipRemove
        place(placeLabel, x: x, height: height, width: max(0, min(placeLabel.fittingWidth, removeX - x)))
        remove.frame = NSRect(
            x: removeX,
            y: (height - AskMetrics.chipRemove) / 2,
            width: AskMetrics.chipRemove,
            height: AskMetrics.chipRemove
        )
    }

    override package func updateLayer() {
        super.updateLayer()
        dashes.frame = bounds
        let inset = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = CGFloat(DesignTokens.Radius.xs)
        dashes.path = CGPath(roundedRect: inset, cornerWidth: radius, cornerHeight: radius, transform: nil)
        dashes.strokeColor = Theme.Color.borderControl.nsColor.cgColor
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }
}

/// The line under an answer being written, `Reading files…   Stop` after a spinner.
package final class AskLiveLine: FlippedView {
    var onStop: (() -> Void)?
    private let spinner = SpinnerView(
        diameter: SpinnerMetrics.diameter,
        line: SpinnerMetrics.line,
        arc: Theme.Color.statusWorking
    )
    private let words = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let stop = ChromeButton("Stop", style: .link)

    init() {
        super.init(frame: .zero)
        stop.textFont = DesignTokens.Text.small.nsFont
        stop.toolTip = "Stop the answer"
        stop.onPress = { [weak self] in self?.onStop?() }
        [spinner, words, stop].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var isSpinning: Bool {
        get { spinner.isSpinning }
        set { spinner.isSpinning = newValue }
    }

    func show(_ activity: AskActivity) {
        let text = AskPanelText.words(of: activity)
        guard words.stringValue != text else { return }
        words.stringValue = text
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        let side = SpinnerMetrics.diameter
        spinner.frame = NSRect(x: 0, y: (height - side) / 2, width: side, height: side)
        let stopWidth = stop.intrinsicContentSize.width
        stop.frame = NSRect(x: bounds.width - stopWidth, y: 0, width: stopWidth, height: height)
        let x = side + AskMetrics.liveGap
        place(words, x: x, height: height, width: max(0, stop.frame.minX - AskMetrics.liveGap - x))
    }
}

/// `Codex not found in your PATH` in a red box, `Ask Claude instead · How to install · Choose…` under it: the agent's
/// program is not on the copy's machine.
package final class AskNotFoundBox: Surface {
    var onChoose: (() -> Void)?
    var onAskInstead: ((AgentKind) -> Void)?
    private let message = TextLabel("", font: Typography.row, color: Theme.Color.statusError).wraps()
    private let askInstead = ChromeButton("", style: .link)
    private let firstSeparator = TextLabel(" · ", font: Typography.row, color: Theme.Color.textBody)
    private let install = ChromeButton("How to install", style: .link)
    private let separator = TextLabel(" · ", font: Typography.row, color: Theme.Color.textBody)
    private let choose = ChromeButton("Choose…", style: .link)
    private var agent: AgentKind?
    private var other: AgentKind?

    init() {
        super.init(
            background: Theme.Color.statusErrorFill,
            border: Theme.Color.statusError,
            cornerRadius: DesignTokens.Radius.sm
        )
        askInstead.textFont = Typography.row
        askInstead.onPress = { [weak self] in
            if let other = self?.other { self?.onAskInstead?(other) }
        }
        install.textFont = Typography.row
        choose.textFont = Typography.row
        install.onPress = { [weak self] in
            if let guide = self?.agent?.installGuide { NSWorkspace.shared.open(guide) }
        }
        choose.onPress = { [weak self] in self?.onChoose?() }
        [message, askInstead, firstSeparator, install, separator, choose].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ agent: AgentKind, choosable: Bool, other: AgentKind?) {
        self.agent = agent
        self.other = other
        askInstead.title = other.map(AskPanelText.askInstead) ?? ""
        askInstead.isHidden = other == nil
        firstSeparator.isHidden = other == nil
        message.stringValue = AskPanelText.notFound(agent)
        separator.isHidden = !choosable
        choose.isHidden = !choosable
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
        let insets = ConnectionDialogMetrics.problemInsets
        let inner = max(0, width - insets.left - insets.right)
        let messageHeight = message.fittingHeight(width: inner)
        let row = CGFloat(DesignTokens.Text.small.lineHeight)
        if apply {
            message.frame = NSRect(x: insets.left, y: insets.top, width: inner, height: messageHeight)
            var x = insets.left
            let y = insets.top + messageHeight + DesignTokens.Space.s2
            for view in [askInstead, firstSeparator, install, separator, choose] where !view.isHidden {
                let viewWidth = (view as? ChromeButton)?.intrinsicContentSize.width ?? separator.fittingWidth
                view.frame = NSRect(x: x, y: y, width: viewWidth, height: row)
                x += viewWidth
            }
        }
        return insets.top + messageHeight + DesignTokens.Space.s2 + row + insets.bottom
    }
}
