import AppKit
import DrakkarCore

/// One line of text drawn exactly as a ``TextLabel`` shows it, for lists that draw their rows.
///
/// A label that never joins a window lends its cell: the cell draws the text into the list with the
/// label's insets, truncation and letter spacing, so a drawn row matches one made of labels.
final class TextStamp {
    private let label: TextLabel

    /// Creates a stamp in a token text style, which brings its letter spacing.
    init(style: TextStyle) {
        label = TextLabel("", style: style)
    }

    /// Creates a stamp in a font that has no token style of its own.
    init(font: NSFont) {
        label = TextLabel("", font: font, color: Theme.Color.textBody)
    }

    /// Takes plain text in `color`, spaced as the style is.
    func set(_ text: String, color: RGBA) {
        label.color = color
        label.stringValue = text
    }

    /// Takes text whose attributes are kept as given.
    func set(_ text: NSAttributedString) {
        label.attributedStringValue = text
    }

    /// The width the text needs on one line, as ``TextLabel/fittingWidth``.
    var fittingWidth: CGFloat { label.fittingWidth }

    /// Draws the text vertically centred in a band of `height` from `top`, as `NSView.place` puts a label.
    func draw(x: CGFloat, top: CGFloat, height: CGFloat, width: CGFloat, in view: NSView) {
        guard width > 0, label.attributedStringValue.length > 0 else { return }
        let lineHeight = min(self.lineHeight, height)
        label.cell?.draw(
            withFrame: NSRect(x: x, y: top + (height - lineHeight) / 2, width: width, height: lineHeight),
            in: view
        )
    }

    /// The height of one line, the same for any text in the stamp's font; measured once, as asking the
    /// label lays it out.
    private lazy var lineHeight: CGFloat = label.fittingSize.height
}
