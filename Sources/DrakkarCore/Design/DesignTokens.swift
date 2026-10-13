/// Values of the Drakkar design system, generated from `Design/tokens.json`.
///
/// Core keeps plain values so both the UI and the terminal configuration can
/// use them; `DrakkarUI` turns them into AppKit colours and fonts.
package enum DesignTokens {}

/// A colour in sRGB with components in `0...1`.
package struct RGBA: Sendable, Hashable {
    package let red: Double
    package let green: Double
    package let blue: Double
    package let alpha: Double

    package init(hex: UInt32, alpha: Double = 1) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
        self.alpha = alpha
    }

    /// The colour as `#RRGGBB`, ignoring alpha.
    package var hexString: String {
        let components = [red, green, blue].map { Int(($0 * 255).rounded()) }
        return "#" + components.map { String($0, radix: 16, uppercase: true).leftPadded(to: 2) }.joined()
    }
}

/// A text style: family, size and line height in points, weight as in CSS.
package struct TextStyle: Sendable, Hashable {
    package let family: String
    package let size: Double
    package let lineHeight: Double
    package let weight: Int
    /// Letter spacing in em.
    package let tracking: Double

    package init(family: String, size: Double, lineHeight: Double, weight: Int, tracking: Double) {
        self.family = family
        self.size = size
        self.lineHeight = lineHeight
        self.weight = weight
        self.tracking = tracking
    }
}

extension String {
    fileprivate func leftPadded(to width: Int) -> String {
        String(repeating: "0", count: max(0, width - count)) + self
    }
}
