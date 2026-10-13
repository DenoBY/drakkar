import AppKit
import DrakkarCore

/// A field with a search icon and a muted note at the right: `⌕ feat         3 matches`.
package final class SearchBox: Surface {
    /// The editable text field inside.
    let field = NSTextField()
    /// The note at the right edge, such as a match count.
    let note = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let icon: IconView
    private let padding: CGFloat
    private let iconSize: CGFloat

    /// Creates a box.
    ///
    /// - Parameters:
    ///   - placeholder: Muted text while empty.
    ///   - font: Text font.
    ///   - iconSize: Size of the search icon.
    ///   - padding: Left and right inner padding.
    init(placeholder: String, font: NSFont, iconSize: CGFloat, padding: CGFloat) {
        icon = IconView(.search, size: iconSize, color: Theme.Color.textMuted)
        self.padding = padding
        self.iconSize = iconSize
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        field.font = font
        field.textColor = Theme.Color.textPrimary.nsColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: font]
        )
        [icon, field, note].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        icon.frame = NSRect(x: padding, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
        let noteWidth = note.stringValue.isEmpty ? 0 : note.fittingWidth
        place(note, x: bounds.width - padding - noteWidth, height: bounds.height, width: noteWidth)
        let x = padding + iconSize + DesignTokens.Space.s6
        let height = field.fittingSize.height
        field.frame = NSRect(
            x: x,
            y: (bounds.height - height) / 2,
            width: max(0, bounds.width - x - padding - noteWidth - (noteWidth > 0 ? DesignTokens.Space.s8 : 0)),
            height: height
        )
    }

    override package func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }
}
