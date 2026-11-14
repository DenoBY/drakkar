#if DEBUG
import AppKit
import DrakkarTerminal
import Foundation

/// One terminal pane that prints a Claude Code transcript with Claude's own SGR styles, for judging
/// terminal colours without running claude.
///
/// Run with `DRAKKAR_HARNESS=terminal` and `DRAKKAR_HARNESS_STATE=claude-like`. The transcript uses
/// the attributes Claude Code's dark theme draws with: default and bold text, faint (SGR 2), ANSI 8
/// grey, truecolor greys (#999999, #666666, #888888 borders), the user-message row background and a
/// diff with its added and removed backgrounds, and a row of glyphs from fallback fonts (⧉, emoji, CJK)
/// that must stay within their cells.
@MainActor
final class ClaudeLikeHarness {
    private let app: TerminalApp
    private var window: NSWindow?

    init(app: TerminalApp) {
        self.app = app
    }

    func shown() -> Self {
        let file = URL(filePath: NSTemporaryDirectory() + "drakkar-claude-like-\(UUID().uuidString).ans")
        try? Self.transcript.write(to: file, atomically: true, encoding: .utf8)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Claude-like transcript"
        // The pane stays open after printing; sleeping keeps the text without a shell prompt.
        window.contentView = TerminalView(
            app: app,
            launch: TerminalLaunch(command: "/bin/cat '\(file.path)'; exec /bin/sleep 86400", exitNotice: .app)
        )
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        return self
    }

    // MARK: - Transcript

    private static let esc = "\u{1B}["
    private static let reset = esc + "0m"
    private static let bold = esc + "1m"
    private static let faint = esc + "2m"
    private static let ansi8 = esc + "90m"

    private static func rgb(_ hex: UInt32) -> String {
        "\(esc)38;2;\(hex >> 16);\((hex >> 8) & 0xFF);\(hex & 0xFF)m"
    }

    private static func background(_ hex: UInt32) -> String {
        "\(esc)48;2;\(hex >> 16);\((hex >> 8) & 0xFF);\(hex & 0xFF)m"
    }

    /// Colours of Claude Code's dark theme.
    private static let claude = rgb(0xD77757)
    private static let secondary = rgb(0x999999)
    private static let subtle = rgb(0x666666)
    private static let border = rgb(0x888888)
    private static let success = rgb(0x4EBA65)
    private static let userRow = background(0x373737)
    private static let added = background(0x225C2B)
    private static let removed = background(0x7A2936)

    private static let width = 78

    private static func padded(_ text: String) -> String {
        text + String(repeating: " ", count: max(0, width - text.count))
    }

    private static var transcript: String {
        let rule = border + String(repeating: "─", count: width) + reset
        let lines = [
            "\(claude)╭\(String(repeating: "─", count: 50))╮\(reset)",
            "\(claude)│\(reset) \(claude)✻\(reset) \(bold)Welcome to Claude Code!\(reset)\(String(repeating: " ", count: 24))\(claude)│\(reset)",
            "\(claude)│\(reset)   \(secondary)/help for help, /status for your current setup\(reset) \(claude)│\(reset)",
            "\(claude)│\(reset)   \(secondary)cwd: /Users/deno/Projects/drakkar\(reset)\(String(repeating: " ", count: 14))\(claude)│\(reset)",
            "\(claude)╰\(String(repeating: "─", count: 50))╯\(reset)",
            "",
            "\(userRow)\(secondary)>\(reset)\(userRow) \(padded("Claude's grey text is hard to read in Drakkar panes").dropLast(2))\(reset)",
            "",
            "● I'll check the terminal colours and the palette first.",
            "",
            "\(success)●\(reset) \(bold)Read\(reset)(Sources/DrakkarTerminal/TerminalConfiguration.swift)",
            "  \(faint)⎿  Read 125 lines\(reset) \(subtle)(ctrl+o to expand)\(reset)",
            "",
            "\(success)●\(reset) \(bold)Bash\(reset)(swift build 2>&1 | tail -2)",
            "  \(faint)⎿\(reset)  \(secondary)Building for debugging...\(reset)",
            "     \(secondary)Build complete! (4.21s)\(reset)",
            "",
            "\(success)●\(reset) \(bold)Update\(reset)(Design/tokens.json)",
            "  \(faint)⎿  Updated Design/tokens.json with 1 addition and 1 removal\(reset)",
            "       \(secondary)73\(reset)        {\"name\": \"ansi-7\", \"value\": \"#A9B7C6\"},",
            "       \(removed)\(secondary)74\(reset)\(removed) -      {\"name\": \"ansi-8\", \"value\": \"#5F6368\"},   \(reset)",
            "       \(added)\(secondary)74\(reset)\(added) +      {\"name\": \"ansi-8\", \"value\": \"#7A8087\"},   \(reset)",
            "       \(secondary)75\(reset)        {\"name\": \"ansi-9\", \"value\": \"#F28B82\"},",
            "",
            "\(ansi8)●\(reset) User answered Claude's questions:",
            "  \(faint)⎿  · Which variant becomes the default? → C\(reset)",
            "     \(faint)\(secondary)└ · Keep faint text at 70%? → Yes\(reset)",
            "",
            "● Done. \(bold)ansi-8\(reset) is now #7A8087 and faint text keeps 70% opacity, so",
            "  hints like timestamps stay readable on the terminal background.",
            "",
            "\(faint)✻ Cooked for 2s · done 12:33 AM\(reset)",
            "",
            "\(claude)✶ Pondering…\(reset) \(faint)(12s · ↑ 1.2k tokens · esc to interrupt)\(reset)",
            "",
            // Glyphs from fallback faces stay inside their cells: ⧉ (Claude Code puts it before file
            // names) and → take one, the emoji and CJK two, so no bracket or letter is covered.
            "[⧉] [⧉Details] [→] [😀] [中文] [abc]",
            "",
            rule,
            "> \(faint)Try \"fix lint errors\"\(reset)",
            rule,
            "  \(ansi8)? for shortcuts\(reset)",
        ]
        // Hide the cursor so every variant shows the same pixels.
        return lines.joined(separator: "\r\n") + "\(esc)?25l"
    }
}
#endif
