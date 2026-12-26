import AppKit
import DrakkarCore
import DrakkarModel

/// The colours of the interface; text styles, spaces, sizes and radii are read from ``DesignTokens`` itself.
package enum Theme {
    package typealias Color = DesignTokens.Color
}

extension RGBA {
    /// The token as an `NSColor` in sRGB.
    package nonisolated var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

extension TextStyle {
    /// The font for this style: the system font for the interface family, otherwise the installed
    /// family, falling back to the system font when it is not installed.
    package var nsFont: NSFont {
        let systemWeight: NSFont.Weight =
            switch weight {
            case ..<450: .regular
            case ..<550: .medium
            case ..<650: .semibold
            default: .bold
            }
        // `system-ui` names no family NSFontManager knows; the system font is asked for directly.
        if family == DesignTokens.Font.sans {
            return .systemFont(ofSize: size, weight: systemWeight)
        }
        // NSFontManager weights run 0...15; 5 is regular, 6 medium, 8 semibold, 9 bold.
        let managerWeight =
            switch weight {
            case ..<450: 5
            case ..<550: 6
            case ..<650: 8
            default: 9
            }
        if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: managerWeight, size: size) {
            return font
        }
        return family == DesignTokens.Font.mono
            ? .monospacedSystemFont(ofSize: size, weight: systemWeight)
            : .systemFont(ofSize: size, weight: systemWeight)
    }

    /// The letter spacing in points, for `.kern` and SwiftUI's `tracking`.
    package var kern: CGFloat {
        size * tracking
    }
}

extension AgentKind {
    /// The colour of its mark: the agent's own colour, muted text for a shell.
    package var markColor: RGBA {
        switch self {
        case .claude: Theme.Color.claudeMark
        case .codex: Theme.Color.codexMark
        #if DEBUG
            case .fake: Theme.Color.textMuted
        #endif
        case .shell: Theme.Color.textMuted
        }
    }
}
