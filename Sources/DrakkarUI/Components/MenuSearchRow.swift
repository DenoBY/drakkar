import AppKit
import DrakkarCore

/// The search row of a menu, as the branch menu has it: a muted magnifier, then a borderless field.
enum MenuSearchRow {
    /// The row's height, the icon and where the field starts.
    static let height: CGFloat = DesignTokens.Size.s32
    static let icon: CGFloat = 14
    static let iconX: CGFloat = DesignTokens.Space.s8
    static let iconTop = ((height - icon) / 2).rounded()
    static let fieldX = iconX + icon + DesignTokens.Space.s8

    /// Makes the field, `placeholder` muted in it.
    static func field(placeholder: String) -> NSTextField {
        let field = NSTextField()
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: DesignTokens.Text.body.nsFont]
        )
        field.font = DesignTokens.Text.body.nsFont
        field.textColor = Theme.Color.textPrimary.nsColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        return field
    }

    /// Makes the magnifier before the field.
    static func iconView() -> IconView {
        IconView(.search, size: icon, color: Theme.Color.textMuted)
    }

    /// Lays out `icon` and `field` in the row whose top left is `origin`, the field ending at `right`.
    static func place(icon: NSView?, field: NSTextField, at origin: NSPoint, right: CGFloat) {
        icon?.frame = NSRect(x: origin.x + iconX, y: origin.y + iconTop, width: Self.icon, height: Self.icon)
        let fieldHeight = field.fittingSize.height
        field.frame = NSRect(
            x: origin.x + fieldX,
            y: origin.y + (height - fieldHeight) / 2,
            width: max(0, right - origin.x - fieldX),
            height: fieldHeight
        )
    }
}
