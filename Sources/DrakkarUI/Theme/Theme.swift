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

    /// The colour at `alpha`, for the light tints the boards draw over a token colour.
    func opacity(_ alpha: Double) -> RGBA {
        let byte = { (value: Double) in UInt32((value * 255).rounded()) }
        return RGBA(hex: byte(red) << 16 | byte(green) << 8 | byte(blue), alpha: alpha)
    }
}

extension TextStyle {
    /// The font for this style; falls back to the system font when the family is not installed.
    package var nsFont: NSFont {
        // NSFontManager weights run 0...15; 5 is regular, 6 medium, 8 semibold.
        let managerWeight =
            switch weight {
            case ..<450: 5
            case ..<550: 6
            default: 8
            }
        if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: managerWeight, size: size) {
            return font
        }
        let fallbackWeight: NSFont.Weight =
            switch weight {
            case ..<450: .regular
            case ..<550: .medium
            default: .semibold
            }
        return family == DesignTokens.Font.mono
            ? .monospacedSystemFont(ofSize: size, weight: fallbackWeight)
            : .systemFont(ofSize: size, weight: fallbackWeight)
    }

    /// The letter spacing in points, for `.kern` and SwiftUI's `tracking`.
    package var kern: CGFloat {
        size * tracking
    }
}
