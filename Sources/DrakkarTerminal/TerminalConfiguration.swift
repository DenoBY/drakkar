import DrakkarCore
import Foundation

/// Terminal settings that Drakkar turns into a libghostty configuration.
///
/// Colours always come from ``DesignTokens``; everything else from the Terminal and
/// Appearance sections of ``Settings``. The user's own Ghostty config is never read.
package struct TerminalConfiguration: Sendable, Hashable {
    /// Font family name as Core Text knows it.
    package var fontFamily: String
    /// Font size in points.
    package var fontSize: Double
    /// Shape of the cursor at the shell prompt; programs that run (claude, vim) get a block.
    package var cursor: Settings.CursorStyle
    /// Lines kept above the visible screen.
    package var scrollbackLines: Int
    /// Whether Option types symbols or acts as Meta (Alt).
    package var optionKey: Settings.OptionKey
    /// Whether selecting text copies it to the clipboard.
    package var copyOnSelect: Bool
    /// Whether shortcuts match the physical key, so ⌘C works on any layout.
    package var shortcutsFollowKeyPosition: Bool

    /// Takes the terminal-related values from the user's settings.
    package init(settings: Settings) {
        fontFamily = settings.terminalFont
        fontSize = settings.terminalFontSize
        cursor = settings.cursor
        scrollbackLines = settings.scrollbackLines
        optionKey = settings.optionKey
        copyOnSelect = settings.copyOnSelect
        shortcutsFollowKeyPosition = settings.shortcutsFollowKeyPosition
    }

    /// The configuration in Ghostty's `key = value` file syntax.
    package var ghosttyConfig: String {
        var lines = [
            "font-family = \(Self.oneLine(fontFamily))",
            "font-size = \(fontSize)",
            "cursor-style = \(cursor == .underline ? "underline" : "block")",
            "scrollback-limit-lines = \(max(0, scrollbackLines))",
            "macos-option-as-alt = \(optionKey.ghosttyValue)",
            "copy-on-select = \(copyOnSelect ? "clipboard" : "false")",
        ]
        lines += Self.colorLines
        lines += Self.behaviorLines
        // As in Ghostty: shell integration draws a bar at the prompt and gives the configured
        // shape back to the program that runs. Its bar is the only prompt shape it can set, so
        // Block and Underline switch it off and apply everywhere.
        lines.append("shell-integration-features = \(cursor == .bar ? "cursor" : "no-cursor")")
        lines += keybindLines
        return lines.joined(separator: "\n") + "\n"
    }

    /// `value` without control characters: a line break in it would end the line and start one of its own.
    private static func oneLine(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter { $0.properties.generalCategory != .control }))
    }

    private static var colorLines: [String] {
        let color = DesignTokens.Color.self
        let palette = [
            color.ansi0, color.ansi1, color.ansi2, color.ansi3, color.ansi4, color.ansi5, color.ansi6, color.ansi7,
            color.ansi8, color.ansi9, color.ansi10, color.ansi11, color.ansi12, color.ansi13, color.ansi14,
            color.ansi15,
        ]
        return [
            "background = \(color.termBackground.hexString)",
            "foreground = \(color.termForeground.hexString)",
            "cursor-color = \(color.termCursor.hexString)",
            "selection-background = \(color.termSelection.hexString)",
            // Unset, Ghostty draws selected text in the window background colour, which is
            // unreadable on the selection colour; keep each cell's own colour, as the editor does.
            "selection-foreground = cell-foreground",
            // Find paints whole cells and takes no alpha: the match colour is mixed with the background
            // beforehand. The text on a match keeps its colour, as in the editor's find.
            "search-background = \(color.searchMatch.over(color.termBackground).hexString)",
            "search-foreground = cell-foreground",
            "search-selected-background = \(color.searchMatchCurrent.hexString)",
            "search-selected-foreground = cell-foreground",
            "minimum-contrast = \(DesignTokens.Terminal.minContrast)",
            "faint-opacity = \(DesignTokens.Terminal.faintOpacity)",
        ] + palette.enumerated().map { "palette = \($0.offset)=\($0.element.hexString)" }
    }

    static let padding = CGSize(width: DesignTokens.Space.Base.s12, height: DesignTokens.Space.Base.s8)

    /// Behaviour Drakkar owns instead of Ghostty: windows, tabs, splits, closing and
    /// prompts belong to the app, so Ghostty must never ask or act on its own.
    private static var behaviorLines: [String] {
        [
            "window-padding-x = \(Int(padding.width))",
            "window-padding-y = \(Int(padding.height))",
            "window-padding-balance = true",
            // Only makes `ghostty_surface_needs_confirm_quit` tell whether a program runs in front
            // of the shell, for "Close the pane?"; Ghostty itself shows no dialog, and the app
            // ignores the flag it passes when it asks to close a surface.
            "confirm-close-surface = true",
            // A command that exits fast would get Ghostty's "failed to launch … Press any
            // key to close the window" text; the app reports the exit itself instead.
            "abnormal-command-exit-runtime = 0",
            // No approved dialog exists for clipboard prompts: programs may write the
            // clipboard but never read it, and multi-line pastes are not confirmed. This is Ghostty's
            // default minus paste protection, and an open risk until a confirmation is designed: text
            // a program wrote with OSC 52 runs its lines when pasted where bracketed paste is off.
            "clipboard-read = deny",
            "clipboard-write = allow",
            "clipboard-paste-protection = false",
        ]
    }

    /// Terminal-level shortcuts; everything else (tabs, splits, windows) is the app menu's.
    private var keybindLines: [String] {
        let key: (_ physical: String, _ character: String) -> String = { physical, character in
            shortcutsFollowKeyPosition ? physical : character
        }
        return [
            "keybind = clear",
            "keybind = super+\(key("key_c", "c"))=copy_to_clipboard",
            "keybind = super+\(key("key_v", "v"))=paste_from_clipboard",
            "keybind = super+\(key("key_a", "a"))=select_all",
            "keybind = super+\(key("equal", "="))=increase_font_size:1",
            "keybind = super+plus=increase_font_size:1",
            "keybind = super+\(key("minus", "-"))=decrease_font_size:1",
            "keybind = super+\(key("digit_0", "0"))=reset_font_size",
            "keybind = super+home=scroll_to_top",
            "keybind = super+end=scroll_to_bottom",
            "keybind = super+page_up=scroll_page_up",
            "keybind = super+page_down=scroll_page_down",
            "keybind = super+arrow_up=jump_to_prompt:-1",
            "keybind = super+arrow_down=jump_to_prompt:1",
        ]
    }
}

extension Settings.OptionKey {
    fileprivate var ghosttyValue: String {
        switch self {
        case .symbols: "false"
        case .leftMeta: "left"
        case .bothMeta: "true"
        }
    }
}
