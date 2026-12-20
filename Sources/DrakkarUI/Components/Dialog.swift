import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of dialogs: footer `padding: 14px 16px`, body `padding: 14px 16px 0`, margins around the card.
enum DialogMetrics {
    static let footerPadding: CGFloat = DesignTokens.Space.s14
    static let bodyInsets = NSEdgeInsets(
        top: DesignTokens.Space.s14,
        left: DesignTokens.Space.s16,
        bottom: 0,
        right: DesignTokens.Space.s16
    )
    /// The card keeps half of this to the window on each side, across and up and down.
    static let windowMargin: CGFloat = 64
    /// Under a body that scrolls, so its last row does not touch the line over the footer.
    static let scrollingBodyBottom: CGFloat = DesignTokens.Space.s14
    /// The card's border.
    static let border = Metrics.borderWidth
    /// A footer with buttons on the left puts its key hint on a row of its own under them
    /// (buttons `padding: 14px 16px 6px`, hint `padding: 0 16px 12px`, mono 11).
    static let hintRowGap: CGFloat = DesignTokens.Space.s6
    static let hintRowHeight = CGFloat(DesignTokens.Text.monoSmall.lineHeight)
    static let hintRowBottom: CGFloat = DesignTokens.Space.s12
    /// The resize zone along an edge of a resizable card: 6 outside it and 2 over its border, so that a
    /// scroller at the edge inside stays within reach.
    static let resizeEdge: CGFloat = 8
    static let resizeOutside: CGFloat = 6
    /// The resize zone at a corner: a square, 6 of it outside the card.
    static let resizeCorner: CGFloat = 14
    /// The widest the leading pane of a split (files, commits) grows to as a resized dialog widens.
    static let leadingPaneMaxWidth: CGFloat = 480
}

private enum DialogKey {
    static let enter: UInt16 = 36
    static let keypadEnter: UInt16 = 76
    static let escape: UInt16 = 53
}

/// A hint of a dialog's key hint line: its default action, under the key ``DialogView/requiresCommandForDefault``
/// sets, or another key.
package enum DialogHint: Equatable, Sendable {
    /// What the default action does: `↵ create`, or `⌘↵ delete` in a dialog that requires ⌘.
    case confirm(String)
    /// Another key and what it does, or a note without a key.
    case key(KeyHint)

    /// `Esc cancel`: the dialog's action is not done yet.
    package static let cancel = DialogHint.key(KeyHint("Esc", "cancel"))
    /// `Esc close`: the dialog is a tool or a view.
    package static let close = DialogHint.key(KeyHint("Esc", "close"))

    /// Another key: `↑↓ select`.
    package static func keys(_ keys: String, _ action: String) -> DialogHint {
        .key(KeyHint(keys, action))
    }

    /// A note after the keys: `last 3 lines`.
    package static func note(_ text: String) -> DialogHint {
        .key(KeyHint("", text))
    }

    /// The hint as the line shows it in a dialog that does or does not require ⌘ for its default.
    package func keyHint(requiresCommand: Bool) -> KeyHint {
        switch self {
        case .confirm(let action): KeyHint(requiresCommand ? "⌘↵" : "↵", action)
        case .key(let hint): hint
        }
    }
}

/// Content of a ``DialogView``: tells how tall it is for a width.
@MainActor
package protocol DialogBody: NSView {
    /// Height the body needs at `width`.
    func height(forWidth width: CGFloat) -> CGFloat
    /// True when the body takes a shorter height than it asks for and scrolls a part of its own; the
    /// dialog then gives it the height left, down to its ``shortestHeight(forWidth:)``, below which the
    /// body scrolls whole.
    var fitsShorterHeight: Bool { get }
    /// Height the body keeps at `width` however short the dialog's share of the window; only for a body
    /// that ``fitsShorterHeight``.
    func shortestHeight(forWidth width: CGFloat) -> CGFloat
    /// False while the body has nothing to give extra height to in a resized dialog, such as a closed
    /// list: the card keeps its default height then.
    var stretchesHeight: Bool { get }
    /// True when a body that ``fitsShorterHeight`` opens at the full height it asks for, as far as the
    /// window allows, rather than at half the window: an editor that fills the card.
    var opensAtFullHeight: Bool { get }
}

extension DialogBody {
    package var fitsShorterHeight: Bool { false }
    package func shortestHeight(forWidth width: CGFloat) -> CGFloat { height(forWidth: width) }
    package var stretchesHeight: Bool { true }
    package var opensAtFullHeight: Bool { false }

    /// Height the body is given beyond what it asks for, in a dialog the user made taller; its list or
    /// text area takes it.
    package var spareHeight: CGFloat {
        max(0, bounds.height - height(forWidth: bounds.width))
    }
}

/// A dialog centred over the window on a scrim: title row, body, footer with a key hint and buttons.
///
/// The card is never taller than the window less the margins: the title row and the footer stay put
/// and the body scrolls, with a line over the footer while it does. A body that ``DialogBody/fitsShorterHeight``
/// grows the card only to half the window, or to its shortest height when that is taller (to its full height
/// when it ``DialogBody/opensAtFullHeight``), and scrolls whole only when the window is too short for that. A focused field of the body, and a view passed to
/// ``reveal(_:)``, are scrolled into sight.
///
/// A dialog with a ``DialogSizeKey`` is resizable: any edge or corner drags it, both sides at once so it
/// stays centred, from its default size up to the window less the margins; a double click there goes back to
/// the default. The size is kept in the host's ``OverlayHost/dialogSizes`` when a drag ends, and the dialog
/// opens at it next time unless its default is bigger then.
///
/// Esc cancels; Return (or ⌘Return when ``requiresCommandForDefault``) runs the default action.
package final class DialogView: Surface {
    /// Runs on Esc and on the Cancel button.
    package var onCancel: (() -> Void)?
    /// Runs on Return or ⌘Return.
    package var onDefault: (() -> Void)?
    /// Runs when the window the dialog is shown in closes with the dialog still on it.
    package var onWindowClose: (() -> Void)?
    /// Whether only ⌘Return runs the default, leaving Return alone to the fields of the body.
    ///
    /// The key hint names the key this sets.
    package var requiresCommandForDefault = false {
        didSet { showHints() }
    }
    /// Keeps the key hint in the footer row right after the buttons at the left, instead of on a row of its own
    /// under them.
    package var hintBesideLeadingButtons = false {
        didSet { needsLayout = true }
    }
    /// Puts the title's accessory at the right end of the title row instead of right after the title.
    package var accessoryAtEnd = false {
        didSet { needsLayout = true }
    }

    private let titleRow = Surface()
    private let titleLabel: TextLabel
    private let titleAccessory: NSView?
    private let body: any DialogBody
    private let bodyScroll = ChromeScrollView()
    private let bodyDocument = FlippedView()
    private let footerLine = Surface()
    private var focusObservation: NSKeyValueObservation?
    private let hint = KeyHintLine()
    private var hints: [DialogHint]
    private var buttons: [ChromeButton]
    private var leadingButtons: [ChromeButton]
    private let dialogWidth: CGFloat
    private weak var host: OverlayHost?
    private let sizeKey: DialogSizeKey?
    private var resizeZones: [DialogResizeZone] = []
    /// The size the user dragged the card to, or the one kept from last time; `nil` for the default.
    private var chosenSize: NSSize?
    private var dragStartSize: NSSize?

    /// Creates a dialog.
    ///
    /// - Parameters:
    ///   - title: Text of the title row.
    ///   - accessory: Shown right after the title, such as `drakkar · This Mac` or `✻ name?`.
    ///   - width: Width of the card; it shrinks to fit narrow windows.
    ///   - body: The content between title and footer.
    ///   - hint: Keyboard hint at the left of the footer: `[.confirm("create"), .cancel]` reads
    ///     `↵ create · Esc cancel`, or `⌘↵ create · Esc cancel` once ``requiresCommandForDefault`` is set.
    ///   - buttons: Footer buttons at the right, left to right.
    ///   - leadingButtons: Footer buttons at the left, left to right, such as `Nothing to set up`; with
    ///     them the key hint, unless empty, moves to a row of its own under the buttons.
    ///   - sizeKey: Makes the dialog resizable, its size kept under this key; `nil` keeps it fixed.
    package init(
        title: String,
        accessory: NSView? = nil,
        width: CGFloat,
        body: any DialogBody,
        hint: [DialogHint],
        buttons: [ChromeButton],
        leadingButtons: [ChromeButton] = [],
        sizeKey: DialogSizeKey? = nil
    ) {
        titleLabel = TextLabel(marked: title, style: DesignTokens.Text.title, color: Theme.Color.textPrimary)
        titleAccessory = accessory
        self.body = body
        hints = hint
        self.buttons = buttons
        self.leadingButtons = leadingButtons
        self.sizeKey = sizeKey
        dialogWidth = width
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        titleRow.dividers = [.bottom]
        titleRow.addSubview(titleLabel)
        if let accessory { titleRow.addSubview(accessory) }
        addSubview(titleRow)
        bodyScroll.drawsBackground = false
        bodyScroll.hasVerticalScroller = true
        bodyScroll.hasHorizontalScroller = false
        bodyScroll.documentView = bodyDocument
        bodyDocument.addSubview(body)
        addSubview(bodyScroll)
        footerLine.dividers = [.top]
        footerLine.isHidden = true
        addSubview(footerLine)
        addSubview(self.hint)
        showHints()
        (leadingButtons + buttons).forEach(addSubview)
        if sizeKey != nil { addResizeZones() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the dialog over `window`.
    package func show(in window: NSWindow, focus: NSView? = nil) {
        guard let host = OverlayHost.of(window) else { return }
        self.host = host
        if let sizeKey, let kept = host.dialogSizes?.dialogSizes[sizeKey.rawValue] {
            chosenSize = NSSize(width: kept.width, height: kept.height)
        }
        frame = frameIn(host)
        // Without a mask AppKit does not tell the card about resizes; it places itself in `resize`.
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        // The window reports a new first responder on the main thread, as it changes it there.
        focusObservation = window.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.revealFocus() }
        }
        host.present(self, scrim: true, dismissOnOutsideClick: nil, focus: focus ?? self)
        // On screen whole at once: until the next layout pass its rows and buttons would have no frames.
        layoutSubtreeIfNeeded()
    }

    /// Shows `title` in the title row instead of the plain title, for a name in a font of its own.
    package func showTitle(_ title: NSAttributedString) {
        let line = NSMutableAttributedString(attributedString: title.drawingAgentMarks())
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        titleLabel.attributedStringValue = line
        needsLayout = true
    }

    /// Removes the dialog without running any action.
    package func close() {
        focusObservation = nil
        host?.dismiss(self)
        host = nil
    }

    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { focusObservation = nil }
        guard let window else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose),
            name: NSWindow.willCloseNotification,
            object: window
        )
    }

    @objc private func windowWillClose() {
        onWindowClose?()
    }

    /// Scrolls the body so that `view`, a view inside it, is in sight: its top first when it is taller.
    package func reveal(_ view: NSView) {
        guard view.isDescendant(of: bodyDocument) else { return }
        layoutSubtreeIfNeeded()
        let clip = bodyScroll.contentView
        let rect = bodyDocument.convert(view.bounds, from: view)
        let visible = clip.bounds
        var top = visible.minY
        if rect.maxY > visible.maxY {
            top = min(rect.maxY + DialogMetrics.scrollingBodyBottom, bodyDocument.frame.height) - visible.height
        }
        top = max(0, min(top, rect.minY))
        // A body that fits does not move, whatever its own list keeps out of sight.
        top = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: top), size: visible.size)).minY
        guard top != visible.minY else { return }
        clip.scroll(to: NSPoint(x: 0, y: top))
        bodyScroll.reflectScrolledClipView(clip)
    }

    /// Scrolls to the field of the body that took the keyboard: a text field, not its field editor,
    /// and a text view with its box.
    private func revealFocus() {
        guard var view = window?.firstResponder as? NSView, view.isDescendant(of: bodyDocument) else { return }
        // Only a field editor stands in for its field; a text view's delegate may be the whole body.
        if let editor = view as? NSText, editor.isFieldEditor, let field = editor.delegate as? NSView,
            field.isDescendant(of: bodyDocument)
        {
            view = field
        }
        if let box = view.enclosingScrollView, box !== bodyScroll, box.isDescendant(of: bodyDocument) { view = box }
        reveal(view)
    }

    /// Replaces the footer's key hint and buttons, for a dialog whose actions change while it stays open.
    ///
    /// - Parameters:
    ///   - hint: Keyboard hint, empty for none.
    ///   - buttons: Buttons at the right, left to right.
    ///   - leadingButtons: Buttons at the left, left to right.
    package func setFooter(hint: [DialogHint], buttons: [ChromeButton], leadingButtons: [ChromeButton] = []) {
        let kept = Set((buttons + leadingButtons).map(ObjectIdentifier.init))
        for button in self.leadingButtons + self.buttons where !kept.contains(ObjectIdentifier(button)) {
            button.removeFromSuperview()
        }
        hints = hint
        showHints()
        self.buttons = buttons
        self.leadingButtons = leadingButtons
        for button in leadingButtons + buttons where button.superview !== self { addSubview(button) }
        if host != nil { bodyDidResize() } else { needsLayout = true }
    }

    /// The key hint line as it reads.
    var hintText: String { hint.text }

    private func showHints() {
        hint.show(hints.map { $0.keyHint(requiresCommand: requiresCommandForDefault) })
    }

    /// Runs the default action for Return typed in a field of the body, unless it waits for ⌘Return.
    package func runDefaultOnReturn() {
        if !requiresCommandForDefault { onDefault?() }
    }

    /// Re-measures after the body changed its height.
    package func bodyDidResize() {
        guard let host else { return }
        frame = frameIn(host)
        needsLayout = true
    }

    // The card stays centred and narrows with the window as it is resized; the size the user chose stays
    // for when the window grows again.
    override package func resize(withOldSuperviewSize oldSize: NSSize) {
        guard let host else { return super.resize(withOldSuperviewSize: oldSize) }
        frame = frameIn(host)
        needsLayout = true
    }

    // MARK: - Resizing

    private func addResizeZones() {
        let edges: [DialogResizeZone.Edges] = [
            .top, .bottom, .left, .right, [.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right],
        ]
        for edge in edges {
            let zone = DialogResizeZone(edge)
            zone.onBegin = { [weak self] in self?.dragStartSize = self?.frame.size }
            zone.onDrag = { [weak self] offset in self?.drag(edge, by: offset) }
            zone.onEnd = { [weak self] in self?.keepSize() }
            zone.onReset = { [weak self] in self?.resetSize() }
            addSubview(zone)
            resizeZones.append(zone)
        }
    }

    /// Sizes the card for a drag of `edges` by `offset` from where it started: twice the offset, as the
    /// opposite side moves too.
    ///
    /// A side the drag does not move keeps the length chosen before, not the one shown: a window too small
    /// for it, or a body with nothing to stretch, must not cost the user the size they kept.
    private func drag(_ edges: DialogResizeZone.Edges, by offset: NSSize) {
        guard let host, let start = dragStartSize else { return }
        let movesWidth = edges.contains(.left) || edges.contains(.right)
        let movesHeight = (edges.contains(.top) || edges.contains(.bottom)) && body.stretchesHeight
        var wanted = chosenSize ?? frame.size
        if movesWidth { wanted.width = start.width + offset.width * 2 * (edges.contains(.right) ? 1 : -1) }
        if movesHeight { wanted.height = start.height + offset.height * 2 * (edges.contains(.bottom) ? 1 : -1) }
        chosenSize = NSSize(width: wanted.width.rounded(), height: wanted.height.rounded())
        frame = frameIn(host)
        // A moved side keeps only the length the card shows: dragged past the window or below the default,
        // it would otherwise keep a size the card never had and jump to it when the window grows.
        chosenSize = NSSize(
            width: movesWidth ? frame.width : wanted.width.rounded(),
            height: movesHeight ? frame.height : wanted.height.rounded()
        )
        needsLayout = true
    }

    /// Keeps the size chosen by the drag; one no bigger than the default is kept as none.
    private func keepSize() {
        guard let host, let sizeKey, let chosen = chosenSize else { return }
        let natural = frameIn(host, chosen: nil).size
        let kept =
            chosen.width <= natural.width && chosen.height <= natural.height
            ? nil : DialogSize(width: Double(chosen.width), height: Double(chosen.height))
        host.dialogSizes?.resizeDialog(sizeKey.rawValue, to: kept)
    }

    /// Goes back to the default size and forgets the kept one.
    private func resetSize() {
        guard let host, let sizeKey else { return }
        chosenSize = nil
        frame = frameIn(host)
        needsLayout = true
        host.dialogSizes?.resizeDialog(sizeKey.rawValue, to: nil)
    }

    /// Places the zones over the edges and corners, reaching past the card.
    private func layoutResizeZones() {
        guard !resizeZones.isEmpty else { return }
        let outside = DialogMetrics.resizeOutside
        let edge = DialogMetrics.resizeEdge
        let corner = DialogMetrics.resizeCorner
        let inside = corner - outside
        let width = bounds.width
        let height = bounds.height
        for zone in resizeZones {
            let edges = zone.edges
            let x: CGFloat
            let zoneWidth: CGFloat
            if edges.contains(.left) || edges.contains(.right) {
                let isCorner = edges.contains(.top) || edges.contains(.bottom)
                zoneWidth = isCorner ? corner : edge
                x = edges.contains(.left) ? -outside : width + outside - zoneWidth
            } else {
                x = inside
                zoneWidth = max(0, width - inside * 2)
            }
            let y: CGFloat
            let zoneHeight: CGFloat
            if edges.contains(.top) || edges.contains(.bottom) {
                let isCorner = edges.contains(.left) || edges.contains(.right)
                zoneHeight = isCorner ? corner : edge
                y = edges.contains(.top) ? -outside : height + outside - zoneHeight
            } else {
                y = inside
                zoneHeight = max(0, height - inside * 2)
            }
            zone.frame = NSRect(x: x, y: y, width: zoneWidth, height: zoneHeight)
        }
    }

    // The zones reach past the card, where AppKit would not look for a subview.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        if !resizeZones.isEmpty, !isHidden {
            let local = convert(point, from: superview)
            if let zone = resizeZones.first(where: { $0.frame.contains(local) }) { return zone }
        }
        return super.hitTest(point)
    }

    /// Whether the key hint sits on a row of its own under buttons at the left.
    private var hasHintRow: Bool {
        !leadingButtons.isEmpty && !hint.text.isEmpty && !hintBesideLeadingButtons
    }

    private var footerHeight: CGFloat {
        guard hasHintRow else { return Metrics.dialogButtonHeight + DialogMetrics.footerPadding * 2 }
        return DialogMetrics.footerPadding + Metrics.dialogButtonHeight + DialogMetrics.hintRowGap
            + DialogMetrics.hintRowHeight + DialogMetrics.hintRowBottom
    }

    private func frameIn(_ host: OverlayHost) -> NSRect {
        frameIn(host, chosen: chosenSize)
    }

    /// The card's size with all of its body, for a window of its own.
    package var naturalSize: NSSize {
        let body = body.height(forWidth: dialogWidth - DialogMetrics.border * 2)
        return NSSize(width: dialogWidth, height: Metrics.dialogTitleHeight + footerHeight + body)
    }

    /// The card's frame centred in `host`: its default size, or `chosen` where that is bigger.
    private func frameIn(_ host: OverlayHost, chosen: NSSize?) -> NSRect {
        let limit = NSSize(
            width: host.bounds.width - DialogMetrics.windowMargin,
            height: host.bounds.height - DialogMetrics.windowMargin
        )
        let width = DialogSizing.side(natural: dialogWidth, chosen: chosen?.width, limit: limit.width)
        let bodyWidth = width - DialogMetrics.border * 2
        let chrome = Metrics.dialogTitleHeight + footerHeight
        var tallest = limit.height
        if body.fitsShorterHeight, !body.opensAtFullHeight {
            tallest = min(tallest, max(chrome + body.shortestHeight(forWidth: bodyWidth), host.bounds.height / 2))
        }
        let natural = max(chrome, min(chrome + body.height(forWidth: bodyWidth), tallest))
        let height =
            body.stretchesHeight
            ? DialogSizing.side(natural: natural, chosen: chosen?.height, limit: max(natural, limit.height)) : natural
        return NSRect(
            x: ((host.bounds.width - width) / 2).rounded(),
            y: ((host.bounds.height - height) / 2).rounded(),
            width: width,
            height: height
        )
    }

    override package func layout() {
        super.layout()
        let inset = DesignTokens.Space.s16
        titleRow.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.dialogTitleHeight)
        let titleWidth = min(titleLabel.fittingWidth, bounds.width - inset * 2)
        titleRow.place(titleLabel, x: inset, height: Metrics.dialogTitleHeight, width: titleWidth)
        if let titleAccessory {
            let size = titleAccessory.fittingSize
            let width = min(size.width, bounds.width - inset * 2 - titleWidth)
            titleAccessory.frame = NSRect(
                x: accessoryAtEnd ? bounds.width - inset - width : inset + titleWidth + DesignTokens.Space.s6,
                y: (Metrics.dialogTitleHeight - size.height) / 2,
                width: width,
                height: size.height
            )
        }
        layoutBody()
        layoutResizeZones()

        let footerTop = bounds.height - footerHeight
        let buttonTop = footerTop + DialogMetrics.footerPadding
        var right = bounds.width - inset
        for button in buttons.reversed() {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(x: right - width, y: buttonTop, width: width, height: Metrics.dialogButtonHeight)
            right -= width + DesignTokens.Space.s8
        }
        guard !leadingButtons.isEmpty else {
            place(hint, x: inset, top: footerTop, height: footerHeight, width: max(0, right - inset))
            return
        }
        var left = inset
        for button in leadingButtons {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(x: left, y: buttonTop, width: width, height: Metrics.dialogButtonHeight)
            left += width + DesignTokens.Space.s8
        }
        if hintBesideLeadingButtons {
            place(hint, x: left, top: footerTop, height: footerHeight, width: max(0, right - left))
            return
        }
        guard hasHintRow else { return }
        let hintTop = buttonTop + Metrics.dialogButtonHeight + DialogMetrics.hintRowGap
        place(hint, x: inset, top: hintTop, height: DialogMetrics.hintRowHeight, width: bounds.width - inset * 2)
    }

    /// Fits the body between the title row and the footer: whole when it fits, else scrolling.
    private func layoutBody() {
        let border = DialogMetrics.border
        let frame = NSRect(
            x: border,
            y: Metrics.dialogTitleHeight,
            width: bounds.width - border * 2,
            height: max(0, bounds.height - Metrics.dialogTitleHeight - footerHeight)
        )
        footerLine.frame = NSRect(x: 0, y: frame.maxY, width: bounds.width, height: 1)
        bodyScroll.frame = frame
        let width = frame.width
        let needed = needed(forWidth: width)
        // Half a point of slack: heights measured at fractional widths round differently.
        let scrolls = needed > frame.height + 0.5
        footerLine.isHidden = !scrolls
        bodyDocument.frame = NSRect(
            x: 0,
            y: 0,
            width: width,
            height: scrolls ? needed + DialogMetrics.scrollingBodyBottom : frame.height
        )
        body.frame = NSRect(x: 0, y: 0, width: width, height: scrolls ? needed : frame.height)
        let clip = bodyScroll.contentView
        let origin = clip.constrainBoundsRect(clip.bounds).origin
        if origin != clip.bounds.origin {
            clip.scroll(to: origin)
            bodyScroll.reflectScrolledClipView(clip)
        }
    }

    /// Height the body scrolls within: all of it, or for a body with a list of its own its shortest.
    private func needed(forWidth width: CGFloat) -> CGFloat {
        body.fitsShorterHeight ? body.shortestHeight(forWidth: width) : body.height(forWidth: width)
    }

    // MARK: - Keyboard

    override package var acceptsFirstResponder: Bool { true }

    override package func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case DialogKey.enter, DialogKey.keypadEnter:
            if event.modifierFlags.contains(.command) { onDefault?() } else { runDefaultOnReturn() }
        case DialogKey.escape:
            onCancel?()
        default:
            super.keyDown(with: event)
        }
    }

    override package func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard host != nil, event.type == .keyDown, event.modifierFlags.contains(.command),
            event.keyCode == DialogKey.enter || event.keyCode == DialogKey.keypadEnter
        else { return super.performKeyEquivalent(with: event) }
        onDefault?()
        return true
    }
}

extension NSView {
    /// The dialog this view is in, `nil` outside one.
    package var enclosingDialog: DialogView? {
        var view = superview
        while let current = view {
            if let dialog = current as? DialogView { return dialog }
            view = current.superview
        }
        return nil
    }
}

/// A dialog body made of wrapped text paragraphs and optional extra views.
package final class TextDialogBody: FlippedView, DialogBody {
    private let parts: [NSView]
    private let insets = DialogMetrics.bodyInsets
    private let spacing: CGFloat

    /// Creates a body of views stacked top to bottom; ``TextLabel``s wrap to the width.
    package init(_ parts: [NSView], spacing: CGFloat = DesignTokens.Space.s12) {
        self.parts = parts
        self.spacing = spacing
        super.init(frame: .zero)
        parts.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    package func height(forWidth width: CGFloat) -> CGFloat {
        let inner = width - insets.left - insets.right
        let heights = parts.map { partHeight($0, width: inner) }
        return insets.top + heights.reduce(0, +) + spacing * CGFloat(max(0, parts.count - 1)) + insets.bottom
    }

    override package func layout() {
        super.layout()
        let inner = bounds.width - insets.left - insets.right
        var y = insets.top
        for part in parts {
            let height = partHeight(part, width: inner)
            part.frame = NSRect(x: insets.left, y: y, width: inner, height: height)
            y += height + spacing
        }
    }

    private func partHeight(_ part: NSView, width: CGFloat) -> CGFloat {
        if let label = part as? TextLabel { return label.fittingHeight(width: width) }
        if let body = part as? any DialogBody { return body.height(forWidth: width) }
        return part.fittingSize.height
    }
}
