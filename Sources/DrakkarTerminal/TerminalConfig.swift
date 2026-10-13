import DrakkarCore
import Foundation

/// Builds the libghostty configuration file from the design tokens.
///
/// Drakkar never reads the user's Ghostty config: terminals always match the app theme.
package enum TerminalConfig {
    /// Config file contents in Ghostty's `key = value` syntax.
    package static func contents(fontFamily: String, fontSize: Double) -> String {
        let color = DesignTokens.Color.self
        let palette = [
            color.ansi0, color.ansi1, color.ansi2, color.ansi3, color.ansi4, color.ansi5, color.ansi6, color.ansi7,
            color.ansi8, color.ansi9, color.ansi10, color.ansi11, color.ansi12, color.ansi13, color.ansi14,
            color.ansi15,
        ]
        var lines = [
            "font-family = \(fontFamily)",
            "font-size = \(fontSize)",
            "background = \(color.termBackground.hexString)",
            "foreground = \(color.termForeground.hexString)",
            "cursor-color = \(color.termCursor.hexString)",
            "selection-background = \(color.termSelection.hexString)",
            "window-padding-x = 8",
            "window-padding-y = 6",
            "confirm-close-surface = false",
        ]
        lines += palette.enumerated().map { "palette = \($0.offset)=\($0.element.hexString)" }
        return lines.joined(separator: "\n") + "\n"
    }
}
