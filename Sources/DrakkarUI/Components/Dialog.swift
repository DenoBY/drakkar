import AppKit
import DrakkarCore

/// Sizes of dialogs, from the dialogs of `Main.dc.html`, `NewWorkspace.dc.html` and `NoGit.dc.html`:
/// footer `padding: 14px 16px`, body `padding: 14px 16px 0`, margins around the card.
enum DialogMetrics {
    static let footerPadding: CGFloat = 14
    static let bodyInsets = NSEdgeInsets(top: 14, left: 16, bottom: 0, right: 16)
    /// The card keeps this much window around it on each side.
    static let windowMargin: CGFloat = 64
    /// The card's border.
    static let border: CGFloat = 1
    /// A footer with buttons on the left puts its key hint on a row of its own under them
    /// (`NewWorkspace.dc.html`, first New workspace: buttons `padding: 14px 16px 6px`, hint
    /// `padding: 0 16px 12px`, mono 11).
    static let hintRowGap: CGFloat = 6
    static let hintRowHeight = CGFloat(DesignTokens.Text.monoSmall.lineHeight)
    static let hintRowBottom: CGFloat = 12
}

private enum DialogKey {
    static let enter: UInt16 = 36
    static let keypadEnter: UInt16 = 76
    static let escape: UInt16 = 53
}

/// Content of a ``DialogView``: tells how tall it is for a width.
@MainActor
package protocol DialogBody: NSView {
    /// Height the body needs at `width`.
    func height(forWidth width: CGFloat) -> CGFloat
}

/// A dialog centred over the window on a scrim: title row, body, footer with a key hint and buttons.
///
/// Esc cancels; Return (or ⌘Return when ``requiresCommandForDefault``) runs the default action.
package final class DialogView: Surface {
    /// Runs on Esc and on the Cancel button.
    package var onCancel: (() -> Void)?
    /// Runs on Return or ⌘Return.
    package var onDefault: (() -> Void)?
    /// Return alone is left to the fields of the body; only ⌘Return runs the default.
    package var requiresCommandForDefault = false

    private let titleRow = Surface()
    private let titleLabel: TextLabel
    private let titleAccessory: NSView?
    private let body: any DialogBody
    private let hint: TextLabel
    private let buttons: [ChromeButton]
    private let leadingButtons: [ChromeButton]
    private let dialogWidth: CGFloat
    private weak var host: OverlayHost?

    /// Creates a dialog.
    ///
    /// - Parameters:
    ///   - title: Text of the title row.
    ///   - accessory: Shown right after the title, such as `drakkar · This Mac` or `✻ name?`.
    ///   - width: Width of the card; it shrinks to fit narrow windows.
    ///   - body: The content between title and footer.
    ///   - hint: Keyboard hint at the left of the footer: `⌘↵ create · Esc close`.
    ///   - buttons: Footer buttons at the right, left to right.
    ///   - leadingButtons: Footer buttons at the left, left to right, such as `Nothing to set up`; with
    ///     them the key hint moves to a row of its own under the buttons.
    package init(
        title: String,
        accessory: NSView? = nil,
        width: CGFloat,
        body: any DialogBody,
        hint: String,
        buttons: [ChromeButton],
        leadingButtons: [ChromeButton] = []
    ) {
        titleLabel = TextLabel(title, style: DesignTokens.Text.title, color: Theme.Color.textPrimary)
        titleAccessory = accessory
        self.body = body
        self.hint = TextLabel(hint, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        self.buttons = buttons
        self.leadingButtons = leadingButtons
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
        addSubview(body)
        addSubview(self.hint)
        (leadingButtons + buttons).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the dialog over `window`.
    package func show(in window: NSWindow, focus: NSView? = nil) {
        guard let host = OverlayHost.of(window) else { return }
        self.host = host
        frame = frameIn(host)
        // Without a mask AppKit does not tell the card about resizes; it places itself in `resize`.
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        host.present(self, scrim: true, dismissOnOutsideClick: nil, focus: focus ?? self)
    }

    /// Removes the dialog without running any action.
    package func close() {
        host?.dismiss(self)
        host = nil
    }

    /// Re-measures after the body changed its height.
    package func bodyDidResize() {
        guard let host else { return }
        frame = frameIn(host)
        needsLayout = true
    }

    // The card stays centred and narrows with the window as it is resized.
    override package func resize(withOldSuperviewSize oldSize: NSSize) {
        guard let host else { return super.resize(withOldSuperviewSize: oldSize) }
        frame = frameIn(host)
        needsLayout = true
    }

    private var footerHeight: CGFloat {
        guard !leadingButtons.isEmpty else { return Metrics.dialogButtonHeight + DialogMetrics.footerPadding * 2 }
        return DialogMetrics.footerPadding + Metrics.dialogButtonHeight + DialogMetrics.hintRowGap
            + DialogMetrics.hintRowHeight + DialogMetrics.hintRowBottom
    }

    private func frameIn(_ host: OverlayHost) -> NSRect {
        let width = min(dialogWidth, host.bounds.width - DialogMetrics.windowMargin)
        let height = Metrics.dialogTitleHeight + body.height(forWidth: width - DialogMetrics.border * 2) + footerHeight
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
        let titleWidth = titleLabel.fittingWidth
        titleRow.place(titleLabel, x: inset, height: Metrics.dialogTitleHeight, width: titleWidth)
        if let titleAccessory {
            let size = titleAccessory.fittingSize
            titleAccessory.frame = NSRect(
                x: inset + titleWidth + DesignTokens.Space.s6,
                y: (Metrics.dialogTitleHeight - size.height) / 2,
                width: min(size.width, bounds.width - inset * 2 - titleWidth),
                height: size.height
            )
        }
        let bodyHeight = bounds.height - Metrics.dialogTitleHeight - footerHeight
        let border = DialogMetrics.border
        body.frame = NSRect(
            x: border,
            y: Metrics.dialogTitleHeight,
            width: bounds.width - border * 2,
            height: bodyHeight
        )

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
        let hintTop = buttonTop + Metrics.dialogButtonHeight + DialogMetrics.hintRowGap
        place(hint, x: inset, top: hintTop, height: DialogMetrics.hintRowHeight, width: bounds.width - inset * 2)
    }

    // MARK: - Keyboard

    override package var acceptsFirstResponder: Bool { true }

    override package func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case DialogKey.enter, DialogKey.keypadEnter:
            if !requiresCommandForDefault || event.modifierFlags.contains(.command) { onDefault?() }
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
