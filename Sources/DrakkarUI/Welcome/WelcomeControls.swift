import AppKit
import DrakkarCore

/// Open folder on Welcome: accent fill, folder icon, semibold title and a dark shortcut.
///
/// ``ChromeButton`` draws shortcuts muted, which does not read on the accent fill.
final class WelcomeOpenButton: NSControl {
    var onPress: (() -> Void)?
    /// A chevron after the title: the press opens a menu, as Open folder ▾ with servers does.
    var showsChevron = false {
        didSet {
            guard showsChevron != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
            superview?.needsLayout = true
        }
    }
    private let title: String
    private let shortcut: String?
    private var pressing = false

    init(title: String, shortcut: String?) {
        self.title = title
        self.shortcut = shortcut
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isFlipped: Bool { true }

    private var titleFont: NSFont { DesignTokens.Text.title.resized(to: DesignTokens.Text.body.size) }
    private var shortcutFont: NSFont { DesignTokens.Text.monoSmall.nsFont }

    override package var intrinsicContentSize: NSSize {
        let titleWidth = (title as NSString).size(withAttributes: [.font: titleFont]).width
        let hint = shortcut.map {
            ($0 as NSString).size(withAttributes: [.font: shortcutFont]).width + DesignTokens.Space.s8
        }
        let chevron = showsChevron ? DesignTokens.Space.s8 + WelcomeMetrics.openChevron : 0
        let width =
            WelcomeMetrics.primaryPadding * 2 + WelcomeMetrics.primaryIcon + DesignTokens.Space.s8 + titleWidth
            + (hint ?? 0) + chevron
        return NSSize(width: ceil(width), height: WelcomeMetrics.primaryHeight)
    }

    override package var fittingSize: NSSize { intrinsicContentSize }

    override package func draw(_ dirtyRect: NSRect) {
        let radius = CGFloat(DesignTokens.Radius.sm)
        (pressing ? Theme.Color.accentText : Theme.Color.accent).nsColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let ink = Theme.Color.backdrop.nsColor
        var x = WelcomeMetrics.primaryPadding
        let icon = WelcomeMetrics.primaryIcon
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.translateBy(x: x, y: (bounds.height - icon) / 2)
            context.scaleBy(x: icon / 24, y: icon / 24)
            context.addPath(Icon.folder.path)
            context.setStrokeColor(ink.cgColor)
            context.setLineWidth(2)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
            context.restoreGState()
        }
        x += icon + DesignTokens.Space.s8
        let titleAttributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: ink]
        let titleSize = (title as NSString).size(withAttributes: titleAttributes)
        (title as NSString).draw(
            at: NSPoint(x: x, y: (bounds.height - titleSize.height) / 2),
            withAttributes: titleAttributes
        )
        x += titleSize.width + DesignTokens.Space.s8
        if showsChevron, let context = NSGraphicsContext.current?.cgContext {
            let side = WelcomeMetrics.openChevron
            context.saveGState()
            context.translateBy(x: x, y: (bounds.height - side) / 2)
            context.scaleBy(x: side / 24, y: side / 24)
            context.addPath(Icon.chevronDown.path)
            context.setStrokeColor(ink.cgColor)
            context.setLineWidth(2)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
            context.restoreGState()
            x += side + DesignTokens.Space.s8
        }
        if let shortcut {
            let attributes: [NSAttributedString.Key: Any] = [.font: shortcutFont, .foregroundColor: ink]
            let size = (shortcut as NSString).size(withAttributes: attributes)
            (shortcut as NSString).draw(
                at: NSPoint(x: x, y: (bounds.height - size.height) / 2),
                withAttributes: attributes
            )
        }
    }

    override package func resetCursorRects() {
        addPointingHand()
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override package func mouseDown(with event: NSEvent) {
        pressing = true
        needsDisplay = true
    }

    override package func mouseUp(with event: NSEvent) {
        let fire = bounds.contains(convert(event.locationInWindow, from: nil))
        pressing = false
        needsDisplay = true
        if fire { onPress?() }
    }

    override package func accessibilityRole() -> NSAccessibility.Role? { .button }

    override package func accessibilityLabel() -> String? { title }

    override package func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

/// The menu of Open folder ▾ while there are servers: this Mac's Finder panel, then each server's folder picker,
/// an offline one with since when.
@MainActor
enum WelcomeOpenMenu {
    static func entries(
        servers: [MachineSummary],
        onThisMac: @escaping () -> Void,
        onServer: @escaping (String) -> Void
    ) -> [MenuEntry] {
        var entries: [MenuEntry] = [.item(MenuItem("This Mac…", icon: .mac, action: onThisMac))]
        for server in servers {
            var row = MenuItem("\(server.name)…", icon: .server) { onServer(server.name) }
            if case .offline(let since) = server.health { row.note = "offline since \(since)" }
            entries.append(.item(row))
        }
        return entries
    }
}

/// A row that knows when the mouse is over it, to show buttons that appear on hover.
package class WelcomeHoverRow: Surface {
    /// True while the mouse is over the row.
    private(set) var isHovered = false {
        didSet { if oldValue != isHovered { hoverChanged() } }
    }
    /// Runs on a click on the row itself (not on its buttons).
    var onClick: ((NSEvent) -> Void)? {
        didSet { showsPointingHand = onClick != nil }
    }
    /// Runs on a right click, with the point in window coordinates.
    var onContextMenu: ((NSPoint) -> Void)?

    /// Shows or hides the hover-only parts.
    func hoverChanged() {}

    override package func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
    }

    override package func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override package func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override package func mouseDown(with event: NSEvent) {}

    override package func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?(event)
    }

    override package func rightMouseDown(with event: NSEvent) {
        if let onContextMenu {
            onContextMenu(event.locationInWindow)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}

/// The search field over the project list: magnifier, placeholder and `⌘F`.
package final class WelcomeSearchField: Surface {
    let field = NSTextField()
    private let icon = IconView(.search, size: WelcomeMetrics.primaryIcon, color: Theme.Color.textMuted)
    private let shortcut = TextLabel("⌘F", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init(placeholder: String) {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        let font = DesignTokens.Text.body.nsFont
        field.font = font
        field.textColor = Theme.Color.textPrimary.nsColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: font]
        )
        [icon, field, shortcut].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        let padding = DesignTokens.Space.s10
        let side = WelcomeMetrics.primaryIcon
        icon.frame = NSRect(x: padding, y: (bounds.height - side) / 2, width: side, height: side)
        let shortcutWidth = shortcut.fittingWidth
        place(shortcut, x: bounds.width - padding - shortcutWidth, height: bounds.height, width: shortcutWidth)
        let x = padding + side + DesignTokens.Space.s8
        let height = field.fittingSize.height
        field.frame = NSRect(
            x: x,
            y: (bounds.height - height) / 2,
            width: max(0, bounds.width - x - shortcutWidth - padding - DesignTokens.Space.s8),
            height: height
        )
    }

    override package func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }
}

/// A name field in a list row: accent border, ↵ saves, Esc cancels, its text selected on open.
package final class WelcomeNameField: Surface, NSTextFieldDelegate {
    let field = NSTextField()
    var onCommit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    private var finished = false

    init(text: String, placeholder: String, font: NSFont) {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.accent,
            cornerRadius: DesignTokens.Radius.sm
        )
        field.stringValue = text
        field.font = font
        field.textColor = Theme.Color.textPrimary.nsColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: font]
        )
        field.delegate = self
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Focuses the field and selects its text.
    func beginEditing() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// Saves what is typed.
    func commit() {
        guard !finished else { return }
        finished = true
        onCommit?(field.stringValue)
    }

    /// Closes without saving.
    func cancel() {
        guard !finished else { return }
        finished = true
        onCancel?()
    }

    /// Lets the field be saved again after a refused name.
    func reopen() {
        finished = false
    }

    override package func layout() {
        super.layout()
        let height = field.fittingSize.height
        let padding = DesignTokens.Space.s6
        field.frame = NSRect(
            x: padding,
            y: (bounds.height - height) / 2,
            width: bounds.width - padding * 2,
            height: height
        )
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancel()
            return true
        default:
            return false
        }
    }
}
