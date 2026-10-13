import AppKit
import DrakkarCore

/// AppKit colours and fonts built from ``DesignTokens``.
package enum Theme {
    package typealias Color = DesignTokens.Color
    package typealias Text = DesignTokens.Text
    package typealias Space = DesignTokens.Space
    package typealias Radius = DesignTokens.Radius
    package typealias Size = DesignTokens.Size
}

extension RGBA {
    /// The token as an `NSColor` in sRGB.
    package var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

extension TextStyle {
    /// The font for this style; falls back to the system font when the family is not installed.
    package var nsFont: NSFont {
        let weight: NSFont.Weight =
            switch self.weight {
            case ..<450: .regular
            case ..<550: .medium
            default: .semibold
            }
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let descriptor = base.fontDescriptor.withFamily(family)
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
}
