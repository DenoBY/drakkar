import AppKit
import DrakkarCore
import DrakkarModel

/// Sizes of buttons: primary `padding: 0 14px`, icon buttons 32×28, the `▾` of "+ New workspace"
/// with an 11-point chevron.
private enum ButtonMetrics {
    static let icon: CGFloat = 15
    static let primaryPadding = Scale.length(14)
    /// Toolbar icon buttons are a little wider than tall.
    static let toolbarExtraWidth = Scale.length(4)
    static let splitChevron: CGFloat = 11
    static let trailingIcon: CGFloat = 10
    /// The icon of an ``ChromeButton/Style/icon`` button.
    static let iconButtonIcon: CGFloat = 16
    /// Icons are drawn on a 24-point grid.
    static let iconGrid: CGFloat = 24
    /// How much of `on-accent` darkens a filled button while ``ChromeButton/isOn``: the ⌄ of a primary split whose
    /// menu is open (Git board, Review footer: `inset 0 0 0 32px rgba(27,28,29,.18)`).
    static let filledOnShade = 0.18
}

/// A button drawn in the Drakkar style.
///
/// Styles: the accent-filled primary action, bordered secondary and destructive
/// buttons, plain text buttons (Cancel), text links, toolbar icon buttons, and full-width rows
/// such as "+ New workspace".
///
/// A disabled button is never dimmed with alpha: a filled one turns `fill-disabled` with a `text-muted`
/// label, any other draws its label, icon and detail in `text-disabled`.
package class ChromeButton: NSControl {
    /// How the button looks.
    package enum Style: Sendable {
        /// Accent fill, dark semibold text: the one main action of a dialog or card.
        case primary
        /// Control border, body text.
        case secondary
        /// Control border, red text: Stop, Delete.
        case destructive
        /// Text only, body colour: Cancel.
        case plain
        /// Accent text without padding: How to install, Use ws-5.
        case link
        /// Icon only, muted; filled while ``ChromeButton/isOn``.
        case toolbar
        /// Control border, small primary text and an icon.
        case outline
        /// Left-aligned row with an icon, accent text: `+ New workspace`.
        case row
        /// Icon only, muted; bright on a pressed-surface square while hovered: the × of a tab.
        case tabClose
        /// Icon only, muted; bright on a selected-surface square while hovered, on a pressed one
        /// while ``ChromeButton/isOn``: the Git log toggle of the status bar.
        case statusIcon
        /// Icon only, `size-control-sm` square, muted; body-coloured on a selected-surface square while hovered or
        /// ``ChromeButton/isOn``: the actions on the title line of an Inbox item, Run now. Its tooltip names it.
        case icon
        /// Small text with no padding or fill, muted; accent while hovered or ``ChromeButton/isOn`` (its menu open):
        /// the quiet actions of an Inbox item, `Start agent ▾ · Add to Backlog`. ``textColor`` lights it up while the
        /// pointer is on what it acts on.
        case quiet
    }

    /// Text of the button; empty for an icon-only button.
    package var title: String {
        didSet { contentChanged() }
    }
    /// Icon before the title.
    package var icon: Icon? {
        didSet { contentChanged() }
    }
    /// A value after the title in mono and muted, such as the chosen mask of `Files *.py ▾`; shortcuts go in
    /// the tooltip and the key hint line, never here.
    package var detail: String? {
        didSet { contentChanged() }
    }
    /// Pressed look for toggles and buttons whose menu is open.
    package var isOn = false {
        didSet { needsDisplay = true }
    }
    /// Runs on click.
    package var onPress: (() -> Void)?
    /// Runs on a click while the button is off, to say why it is: `Can't merge: dev-1 is offline`.
    package var onPressWhileOff: (() -> Void)?
    /// Takes no press from the second click of a double-click: for a button that appears where the
    /// first click just opened something, such as the empty state of a project opened from a list.
    package var ignoresRepeatClicks = false
    /// Overrides the font of the style.
    package var textFont: NSFont? {
        didSet { contentChanged() }
    }
    /// Overrides the text colour of the style while enabled.
    package var textColor: RGBA? {
        didSet { needsDisplay = true }
    }
    /// Overrides the text colour while the pointer is over the enabled button, ahead of ``textColor``.
    package var hoverTextColor: RGBA? {
        didSet { needsDisplay = true }
    }
    /// Fills the button with this colour instead of the style's own while enabled: the red Rollback.
    package var fillColor: RGBA? {
        didSet { needsDisplay = true }
    }
    /// Draws an agent's mark in the title in the agent's colour while enabled, as in
    /// `Ask ✻ claude`; for a button without a fill, where the colour shows.
    package var accentsAgentMark = false {
        didSet { needsDisplay = true }
    }
    /// Starts the content at the left padding instead of centring it: buttons stacked to one width.
    package var alignsLeading = false {
        didSet { needsDisplay = true }
    }
    /// An icon after the title, such as the chevron of a button that opens a menu.
    package var trailingIcon: Icon? {
        didSet { contentChanged() }
    }
    /// A filled dot of this colour in place of the icon until the pointer comes onto the button: the unsaved edits
    /// of a file's tab, whose dot turns into its × under the pointer.
    package var restingDot: RGBA? {
        didSet { needsDisplay = true }
    }

    /// Size of the icon in points.
    package var iconSize: CGFloat = ButtonMetrics.icon {
        didSet { contentChanged() }
    }
    /// Where the content starts in place of the style's padding: a button lined up with the rows around it.
    package var leadingPadding: CGFloat? {
        didSet { contentChanged() }
    }
    /// The gap between the icon and the title in place of the style's.
    package var iconTitleGap: CGFloat? {
        didSet { contentChanged() }
    }
    /// The side where the button meets the other half of a split button, drawn square; `nil` rounds all four corners.
    package var joinedSide: JoinedSide? {
        didSet { needsDisplay = true }
    }

    /// A side of a button that meets another.
    package enum JoinedSide: Sendable {
        case leading, trailing
    }

    package let style: Style
    private var hovering = false
    private var pressing = false
    /// Watches the app's releases while a press that began on this button lasts.
    private var releaseMonitor: Any?
    /// The name given with `setAccessibilityLabel`, which an icon-only button needs; otherwise the title.
    private var spokenLabel: String?

    /// Creates a button; set its frame or use its intrinsic size.
    package init(_ title: String = "", icon: Icon? = nil, style: Style, onPress: (() -> Void)? = nil) {
        self.title = title
        self.icon = icon
        self.style = style
        self.onPress = onPress
        super.init(frame: .zero)
        toolTip = nil
        if style == .icon { iconSize = ButtonMetrics.iconButtonIcon }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        if let releaseMonitor { NSEvent.removeMonitor(releaseMonitor) }
    }

    override package var isFlipped: Bool { true }

    override package var isEnabled: Bool {
        didSet {
            if !isEnabled { hovering = false }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    private func contentChanged() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    // MARK: - Metrics

    private var titleFont: NSFont {
        textFont ?? defaultFont
    }

    private var defaultFont: NSFont {
        switch style {
        case .primary: Typography.button
        case .outline, .quiet: DesignTokens.Text.small.nsFont
        case .row: DesignTokens.Text.body.nsFont
        default: Typography.row
        }
    }

    private var padding: CGFloat { leadingPadding ?? stylePadding }

    private var stylePadding: CGFloat {
        switch style {
        case .primary: ButtonMetrics.primaryPadding
        case .secondary, .destructive, .plain: DesignTokens.Space.s12
        case .outline, .row: DesignTokens.Space.s10
        case .link, .toolbar, .tabClose, .statusIcon, .icon, .quiet: 0
        }
    }

    private var isFilled: Bool {
        style == .primary || fillColor != nil
    }

    private var foreground: RGBA {
        if !isEnabled { return isFilled ? Theme.Color.textMuted : Theme.Color.textDisabled }
        if style == .quiet, isOn || hovering { return Theme.Color.accentText }
        if hovering, let hoverTextColor { return hoverTextColor }
        if let textColor { return textColor }
        switch style {
        case .primary: return Theme.Color.onAccent
        case .secondary, .plain: return Theme.Color.textBody
        case .destructive: return Theme.Color.statusError
        case .link, .row: return hovering ? Theme.Color.accentTextHover : Theme.Color.accentText
        case .toolbar: return Theme.Color.textMuted
        case .tabClose: return hovering || pressing ? Theme.Color.textPrimary : Theme.Color.textMuted
        case .statusIcon: return isOn || hovering || pressing ? Theme.Color.textPrimary : Theme.Color.textMuted
        case .icon: return isOn || hovering || pressing ? Theme.Color.textBody : Theme.Color.textMuted
        case .quiet: return Theme.Color.textMuted
        case .outline: return Theme.Color.textPrimary
        }
    }

    private var titleWidth: CGFloat {
        title.isEmpty ? 0 : ceil(titleText.size().width)
    }

    /// The title as drawn: agent marks in it drawn (``NSAttributedString/drawingAgentMarks()``), in the
    /// agent's colour where ``accentsAgentMark`` asks for it.
    private var titleText: NSAttributedString {
        let text = NSMutableAttributedString(
            string: title,
            attributes: [.font: titleFont, .foregroundColor: foreground.nsColor]
        )
        if accentsAgentMark, isEnabled, !isFilled {
            for agent in AgentKind.agents {
                for range in title.ranges(of: agent.mark) {
                    text.addAttribute(
                        .foregroundColor,
                        value: agent.markColor.nsColor,
                        range: NSRange(range, in: title)
                    )
                }
            }
        }
        return text.drawingAgentMarks()
    }

    private var detailWidth: CGFloat {
        guard let detail else { return 0 }
        return ceil((detail as NSString).size(withAttributes: [.font: DesignTokens.Text.monoSmall.nsFont]).width)
    }

    private var iconGap: CGFloat {
        iconTitleGap ?? (style == .row ? DesignTokens.Space.s10 : DesignTokens.Space.s6)
    }

    /// Between the title and the trailing icon.
    private var trailingGap: CGFloat {
        style == .quiet ? DesignTokens.Space.s4 : DesignTokens.Space.s6
    }

    override package var intrinsicContentSize: NSSize {
        if style == .toolbar, title.isEmpty {
            return NSSize(
                width: DesignTokens.Size.control + ButtonMetrics.toolbarExtraWidth,
                height: DesignTokens.Size.control
            )
        }
        if style == .icon, title.isEmpty {
            return NSSize(width: DesignTokens.Size.controlSm, height: DesignTokens.Size.controlSm)
        }
        var width = padding * 2 + titleWidth
        if icon != nil { width += iconSize + (title.isEmpty ? 0 : iconGap) }
        if detail != nil { width += DesignTokens.Space.s6 + detailWidth }
        if trailingIcon != nil { width += ButtonMetrics.trailingIcon + trailingGap }
        return NSSize(width: ceil(width), height: Metrics.dialogButtonHeight)
    }

    override package var fittingSize: NSSize { intrinsicContentSize }

    // MARK: - Drawing

    override package func draw(_ dirtyRect: NSRect) {
        let small = style == .tabClose || style == .statusIcon
        let radius = CGFloat(small ? DesignTokens.Radius.xs : DesignTokens.Radius.sm)
        let shape =
            joinedSide.map { Self.shape(bounds, radius: radius, square: $0) }
            ?? NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        if let fill = backgroundColor {
            fill.nsColor.setFill()
            shape.fill()
            if isOn, isEnabled, isFilled {
                Theme.Color.onAccent.opacity(ButtonMetrics.filledOnShade).nsColor.setFill()
                shape.fill()
            }
        }
        if [.secondary, .destructive, .outline].contains(style) {
            let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            Theme.Color.borderControl.nsColor.setStroke()
            border.lineWidth = 1
            border.stroke()
        }
        drawContent()
    }

    /// `rect` with rounded corners but on the `square` side.
    private static func shape(_ rect: NSRect, radius: CGFloat, square: JoinedSide) -> NSBezierPath {
        let path = NSBezierPath()
        let left = square == .leading ? 0 : radius
        let right = square == .trailing ? 0 : radius
        path.move(to: NSPoint(x: rect.minX + left, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX - right, y: rect.minY))
        path.appendArc(
            from: NSPoint(x: rect.maxX, y: rect.minY),
            to: NSPoint(x: rect.maxX, y: rect.minY + right),
            radius: right
        )
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - right))
        path.appendArc(
            from: NSPoint(x: rect.maxX, y: rect.maxY),
            to: NSPoint(x: rect.maxX - right, y: rect.maxY),
            radius: right
        )
        path.line(to: NSPoint(x: rect.minX + left, y: rect.maxY))
        path.appendArc(
            from: NSPoint(x: rect.minX, y: rect.maxY),
            to: NSPoint(x: rect.minX, y: rect.maxY - left),
            radius: left
        )
        path.line(to: NSPoint(x: rect.minX, y: rect.minY + left))
        path.appendArc(
            from: NSPoint(x: rect.minX, y: rect.minY),
            to: NSPoint(x: rect.minX + left, y: rect.minY),
            radius: left
        )
        path.close()
        return path
    }

    private var backgroundColor: RGBA? {
        if isFilled, !isEnabled { return Theme.Color.fillDisabled }
        if let fillColor { return fillColor }
        switch style {
        case .primary:
            return Theme.Color.accent
        case .toolbar:
            return isOn || pressing || hovering ? Theme.Color.surfaceSelected : nil
        case .tabClose:
            return pressing || hovering ? Theme.Color.surfacePressed : nil
        case .statusIcon:
            if isOn { return Theme.Color.surfacePressed }
            return pressing || hovering ? Theme.Color.surfaceSelected : nil
        case .icon:
            return isOn || pressing || hovering ? Theme.Color.surfaceSelected : nil
        case .quiet:
            return nil
        case .row:
            return isOn ? Theme.Color.surfacePressed : (pressing ? Theme.Color.surfaceSelected : nil)
        case .plain:
            return pressing ? Theme.Color.surfaceSelected : nil
        case .secondary, .destructive, .outline:
            return pressing || hovering ? Theme.Color.surfaceSelected : nil
        case .link:
            return nil
        }
    }

    private func drawContent() {
        if let restingDot, !hovering, !pressing {
            let size = Metrics.dotLarge
            restingDot.nsColor.setFill()
            NSBezierPath(
                ovalIn: NSRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
            ).fill()
            return
        }
        var contentWidth = titleWidth
        if icon != nil { contentWidth += iconSize + (title.isEmpty ? 0 : iconGap) }
        if detail != nil { contentWidth += DesignTokens.Space.s6 + detailWidth }
        if trailingIcon != nil { contentWidth += ButtonMetrics.trailingIcon + trailingGap }
        var x = style == .row || alignsLeading ? padding : max(0, (bounds.width - contentWidth) / 2)
        if let icon {
            let iconRect = NSRect(x: x, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
            drawIcon(icon, in: iconRect)
            x += iconSize + (title.isEmpty ? 0 : iconGap)
        }
        if !title.isEmpty {
            let text = titleText
            let size = text.size()
            let available = bounds.width - x - padding
            text.draw(
                with: NSRect(x: x, y: (bounds.height - size.height) / 2, width: available, height: size.height),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                context: nil
            )
            x += min(titleWidth, available)
        }
        if let detail {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: DesignTokens.Text.monoSmall.nsFont,
                .foregroundColor: (isEnabled ? Theme.Color.textMuted : foreground).nsColor,
            ]
            let size = (detail as NSString).size(withAttributes: attributes)
            (detail as NSString).draw(
                at: NSPoint(x: x + DesignTokens.Space.s6, y: (bounds.height - size.height) / 2),
                withAttributes: attributes
            )
        }
        if let trailingIcon {
            let side = ButtonMetrics.trailingIcon
            drawIcon(
                trailingIcon,
                in: NSRect(x: x + trailingGap, y: (bounds.height - side) / 2, width: side, height: side)
            )
        }
    }

    private func drawIcon(_ icon: Icon, in rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = rect.width / ButtonMetrics.iconGrid
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: scale, y: scale)
        context.addPath(icon.path)
        context.setStrokeColor(foreground.nsColor.cgColor)
        context.setLineWidth(icon.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }

    // MARK: - Mouse

    override package func resetCursorRects() {
        if isEnabled { addPointingHand() }
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }

    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        endPress()
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        window?.invalidateCursorRects(for: self)
    }

    override package func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
        // A button that moves from under a resting mouse, as the strip's + does when a shortcut opens a tab,
        // gets no `mouseExited`, and one that moves under it no `mouseEntered`.
        let inside = isEnabled && isMouseInside
        if hovering != inside {
            hovering = inside
            needsDisplay = true
        }
    }

    // The hand must beat the I-beam of an editor under a floating button; a disabled button shows the arrow.
    override package func cursorUpdate(with event: NSEvent) {
        (isEnabled ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override package func mouseEntered(with event: NSEvent) {
        // A disabled button does not light up: there is nothing to press.
        hovering = isEnabled
        needsDisplay = true
    }

    override package func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override package func mouseDown(with event: NSEvent) {
        guard isEnabled else {
            if event.clickCount == 1 { onPressWhileOff?() }
            return
        }
        guard !ignoresRepeatClicks || event.clickCount == 1 else { return }
        pressing = true
        needsDisplay = true
        watchRelease()
    }

    override package func mouseDragged(with event: NSEvent) {
        // A drag that began elsewhere and passes over the button presses nothing.
        guard releaseMonitor != nil else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if inside != pressing {
            pressing = inside
            needsDisplay = true
        }
    }

    override package func mouseUp(with event: NSEvent) {
        let fire = pressing && bounds.contains(convert(event.locationInWindow, from: nil))
        endPress()
        if fire, isEnabled { onPress?() }
    }

    // AppKit can hand the release of a press to another view or drop it, and the pressed fill would stay
    // at rest; the app's own release ends the press too, once it has reached its view.
    private func watchRelease() {
        guard releaseMonitor == nil else { return }
        releaseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            DispatchQueue.main.async { self?.endPress() }
            return event
        }
    }

    private func endPress() {
        if let releaseMonitor { NSEvent.removeMonitor(releaseMonitor) }
        releaseMonitor = nil
        guard pressing else { return }
        pressing = false
        needsDisplay = true
    }

    override package func accessibilityRole() -> NSAccessibility.Role? { .button }

    override package func accessibilityLabel() -> String? {
        spokenLabel ?? (title.isEmpty ? toolTip : AgentMark.spoken(title))
    }

    override package func setAccessibilityLabel(_ label: String?) {
        spokenLabel = label
    }

    override package func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }
}

/// A button with a separate `▾` part for more choices, as "+ New workspace ▾".
package final class SplitChromeButton: FlippedView {
    /// The main part: one click runs the default choice.
    package let main: ChromeButton
    /// The `▾` part: opens the menu with the other choices.
    package let more: ChromeButton
    /// The space kept free at the right of the `▾` part.
    package var trailingInset: CGFloat = 0 {
        didSet { needsLayout = true }
    }

    /// Creates the pair; `onMore` receives the `▾` button to anchor its menu.
    package init(
        _ title: String,
        icon: Icon? = .plus,
        style: ChromeButton.Style = .row,
        onMain: @escaping () -> Void,
        onMore: @escaping (ChromeButton) -> Void
    ) {
        main = ChromeButton(title, icon: icon, style: style, onPress: onMain)
        more = ChromeButton(icon: .chevronDown, style: .toolbar)
        super.init(frame: .zero)
        more.iconSize = ButtonMetrics.splitChevron
        more.onPress = { [weak more] in
            guard let more else { return }
            onMore(more)
        }
        addSubview(main)
        addSubview(more)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The middle of the `▾` part of a pair `width` wide with `trailingInset`, for a mark in the same column.
    package static func moreMidX(width: CGFloat, trailingInset: CGFloat) -> CGFloat {
        width - trailingInset - DesignTokens.Size.control / 2
    }

    override package func layout() {
        super.layout()
        let side = DesignTokens.Size.control
        let moreX = Self.moreMidX(width: bounds.width, trailingInset: trailingInset) - side / 2
        main.frame = NSRect(x: 0, y: 0, width: moreX - DesignTokens.Space.s2, height: bounds.height)
        more.frame = NSRect(x: moreX, y: (bounds.height - side) / 2, width: side, height: side)
    }
}
