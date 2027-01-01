package enum TerminalReset {
    package static let whole = Array("\u{1B}c".utf8)

    /// It names every mode a program may have left on, the Kitty keyboard flags of both screens, the style and the
    /// link: DECSTR alone leaves them.
    package static let keepingScrollback = Array(
        [
            "\u{18}", "\u{1B}[0m", "\u{1B}[=0;1u", "\u{1B}[?1049l", "\u{1B}[!p", "\u{1B}[0m",
            "\u{1B}]8;;\u{1B}\\", "\u{1B}[=0;1u", "\u{1B}[>4;0m",
            "\u{1B}[?1000;1002;1003;1004;1006;2004;2026;2031;2048;1l", "\u{1B}[4l", "\u{1B}[?7;25h",
            "\u{1B}[r", "\u{1B}[H", "\u{1B}[2J",
        ].joined().utf8
    )
}
