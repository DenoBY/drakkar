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

    private init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        alpha = 1
    }

    /// The opaque colour this one makes when painted over `background`, for places that take no alpha.
    package func over(_ background: RGBA) -> RGBA {
        let blend = { (top: Double, bottom: Double) in top * alpha + bottom * (1 - alpha) }
        return RGBA(
            red: blend(red, background.red),
            green: blend(green, background.green),
            blue: blend(blue, background.blue)
        )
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

/// A drop shadow straight down, as CSS `box-shadow: 0 <y> <blur> <color>`.
package struct ShadowStyle: Sendable, Hashable {
    package let color: RGBA
    /// How far down the shadow falls, in points.
    package let y: Double
    /// The CSS blur radius in points.
    package let blur: Double

    package init(color: RGBA, y: Double, blur: Double) {
        self.color = color
        self.y = y
        self.blur = blur
    }

    /// The blur as a Core Animation or SwiftUI shadow radius: half the CSS blur draws the same falloff.
    package var radius: Double { blur / 2 }
}

extension DesignTokens {
    /// Drop shadows. `tokens.json` gives the colour; the offset and blur are in its usage line.
    package enum Shadow {
        /// Menus and dropdown lists over the page, `0 8px 24px` in `shadow-menu`.
        ///
        /// Without it a list over a surface of its own colour looks see-through.
        package static let menu = ShadowStyle(color: Color.shadowMenu, y: 8, blur: 24)
    }
}

extension String {
    fileprivate func leftPadded(to width: Int) -> String {
        String(repeating: "0", count: max(0, width - count)) + self
    }
}
