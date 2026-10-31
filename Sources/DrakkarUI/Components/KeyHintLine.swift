import AppKit
import DrakkarCore
import SwiftUI

/// A key and what it does, as a key hint line shows it: `⌘↵ apply`.
package struct KeyHint: Equatable, Sendable {
    package var keys: String
    package var action: String

    package init(_ keys: String, _ action: String) {
        self.keys = keys
        self.action = action
    }
}

/// The key hint line of dialogs, menus, panels and strips: `⌘↵ apply · Esc cancel`.
///
/// Mono-small and muted, each key before what it does, ` · ` between the hints. Every key hint line of the
/// app is this view, or ``attributed(_:)`` in a status bar, so they all read alike.
package final class KeyHintLine: NSView {
    private static let separator = " · "
    /// A text field draws its text this far in from its frame: the line fragment padding of its text.
    private static let textInset: CGFloat = 2
    private let label = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    /// Creates a line showing `hints`.
    package init(_ hints: [KeyHint] = []) {
        super.init(frame: .zero)
        label.stringValue = Self.line(hints)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The whole line as it reads.
    package var text: String { label.stringValue }

    /// Shows `hints` in place of the line.
    package func show(_ hints: [KeyHint]) {
        label.stringValue = Self.line(hints)
        needsLayout = true
    }

    /// The line `hints` make: `⌘↵ apply · Esc cancel`; a hint without keys reads as its action alone.
    package static func line(_ hints: [KeyHint]) -> String {
        hints.map { $0.keys.isEmpty ? $0.action : "\($0.keys) \($0.action)" }.joined(separator: separator)
    }

    /// The line `hints` make in its style, for a status bar that lays out attributed text.
    package static func attributed(_ hints: [KeyHint]) -> NSAttributedString {
        NSAttributedString(
            string: line(hints),
            attributes: [
                .font: DesignTokens.Text.monoSmall.nsFont,
                .foregroundColor: Theme.Color.textMuted.nsColor,
            ]
        )
    }

    /// The width the line needs.
    package var fittingWidth: CGFloat { label.fittingWidth }

    override package var fittingSize: NSSize { label.fittingSize }

    override package var isFlipped: Bool { true }

    /// The stretch from `keys` to the end of what they do, in the line's coordinates, for a hint that
    /// also acts on a click; `nil` when the line has no such keys.
    package func span(of keys: String) -> NSRect? {
        let text = label.attributedStringValue
        let string = text.string as NSString
        let start = string.range(of: keys)
        guard start.location != NSNotFound else { return nil }
        let rest = NSRange(location: start.location, length: string.length - start.location)
        let next = string.range(of: Self.separator, range: rest)
        let end = next.location == NSNotFound ? string.length : next.location
        let width = { (length: Int) in
            text.attributedSubstring(from: NSRange(location: 0, length: length)).size().width
        }
        let textX = label.frame.minX + Self.textInset
        let minX = textX + width(start.location)
        let maxX = min(label.frame.maxX, textX + width(end))
        return NSRect(x: minX, y: 0, width: max(0, maxX - minX), height: bounds.height)
    }

    override package func layout() {
        super.layout()
        place(label, x: 0, height: bounds.height, width: bounds.width)
    }

    // Clicks go to the view the line sits in, which knows what a hint does.
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The key hint line in a SwiftUI view: the text of ``KeyHintLine`` in its colour, in `font`, a mono-small
/// font scaled as the view's own text is.
struct KeyHintText: View {
    var hints: [KeyHint]
    var font: Font

    init(_ hints: [KeyHint], font: Font) {
        self.hints = hints
        self.font = font
    }

    var body: some View {
        Text(KeyHintLine.line(hints))
            .font(font)
            .foregroundStyle(Theme.Color.textMuted.color)
            .lineLimit(1)
    }
}

/// `↵ rename · Esc cancel` by a name edited in place: a key hint line whose two hints also act on a click.
package final class EditKeyHints: FlippedView {
    /// Runs on a click on the ↵ hint.
    package var onCommit: (() -> Void)?
    /// Runs on a click on the Esc hint.
    package var onCancel: (() -> Void)?
    private let line: KeyHintLine

    /// Creates the line; `action` is what ↵ does, as `rename`.
    package init(action: String, onCommit: (() -> Void)? = nil, onCancel: (() -> Void)? = nil) {
        line = KeyHintLine([KeyHint("↵", action), KeyHint("Esc", "cancel")])
        self.onCommit = onCommit
        self.onCancel = onCancel
        super.init(frame: .zero)
        addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The width the line needs.
    package var fittingWidth: CGFloat { line.fittingWidth }

    override package func layout() {
        super.layout()
        line.frame = bounds
        window?.invalidateCursorRects(for: self)
    }

    private func rect(of keys: String) -> NSRect? {
        line.span(of: keys).map { line.convert($0, to: self) }
    }

    override package func resetCursorRects() {
        for keys in ["↵", "Esc"] {
            if let rect = rect(of: keys) { addPointingHand(over: rect) }
        }
    }

    override package func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if rect(of: "↵")?.contains(point) == true {
            onCommit?()
        } else if rect(of: "Esc")?.contains(point) == true {
            onCancel?()
        }
    }
}
