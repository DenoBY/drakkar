import AppKit
import DrakkarCore

/// Fonts, colours and sizes of the transcript, from the theme.
struct TranscriptStyle {
    let font: NSFont
    let boldFont: NSFont
    let italicFont: NSFont
    let boldItalicFont: NSFont
    let timeFont: NSFont
    let charWidth: CGFloat
    let lineHeight: CGFloat
    /// From the top of a row to the baseline of its text.
    let baseline: CGFloat

    /// Width of the gutter column; also the step between text levels. 22 pt on the Session board.
    static let gutterWidth = Theme.Space.s20 + Theme.Space.s2
    /// Space above a prompt card. 22 pt on the Session board.
    static let promptGap = Theme.Space.s20 + Theme.Space.s2
    /// The accent bar on the left edge of the current prompt card.
    static let currentEdgeWidth = Theme.Space.s2
    /// The scroll bar under a table or code block wider than the view.
    static let stripBarHeight = Theme.Space.s4
    /// The narrowest the thumb of that scroll bar gets.
    static let stripThumbMinWidth = Theme.Space.s24

    /// Tool output, 7.3:1 on the transcript background (the answer is 9.7:1).
    private static let outputText = RGBA(hex: 0xB4BBC3)
    /// Line numbers and rules, 4.9:1 (`text-faint` is 3:1, too dim for a transcript).
    private static let faintText = RGBA(hex: 0x8A9096)

    init() {
        let terminal = Theme.Text.terminal
        let font = terminal.nsFont
        let fonts = NSFontManager.shared
        self.font = font
        boldFont = fonts.convert(font, toHaveTrait: .boldFontMask)
        italicFont = fonts.convert(font, toHaveTrait: .italicFontMask)
        boldItalicFont = fonts.convert(boldFont, toHaveTrait: .italicFontMask)
        timeFont = Theme.Text.monoSmall.nsFont
        charWidth = font.maximumAdvancement.width
        lineHeight = terminal.lineHeight.rounded()
        let glyphHeight = font.ascender - font.descender
        baseline = ((lineHeight - glyphHeight) / 2 + font.ascender).rounded()
    }

    func geometry(width: CGFloat) -> TranscriptGeometry {
        let timeWidth = ("00:00" as NSString).size(withAttributes: [.font: timeFont]).width
        return TranscriptGeometry(
            width: width,
            charWidth: charWidth,
            lineHeight: lineHeight,
            gutterWidth: Self.gutterWidth,
            paddingTop: Theme.Space.s12,
            paddingLeft: Theme.Space.s24,
            paddingRight: Theme.Space.s28,
            paddingBottom: Theme.Space.s24,
            itemGap: Theme.Space.s10,
            promptGap: Self.promptGap,
            cardPadding: CGSize(width: Theme.Space.s12, height: Theme.Space.s8),
            cardMarginBottom: Theme.Space.s8,
            cardMarkerWidth: charWidth + Theme.Space.s10,
            cardTimeWidth: ceil(timeWidth) + Theme.Space.s10,
            stripBarSpace: Theme.Space.s12
        )
    }

    func color(_ ink: TranscriptInk) -> NSColor {
        let token: RGBA =
            switch ink {
            case .primary: Theme.Color.textPrimary
            case .body, .terminal: Theme.Color.termForeground
            case .muted: Theme.Color.textMuted
            case .output: Self.outputText
            case .faint: Self.faintText
            case .done: Theme.Color.statusDone
            case .error: Theme.Color.statusError
            case .accent: Theme.Color.accent
            case .syntax(let role): role.color
            }
        return token.nsColor
    }

    func color(_ mark: TranscriptMark) -> NSColor {
        switch mark {
        case .inlineCode: Theme.Color.surfaceChrome.nsColor
        case .addedWord: Theme.Color.diffAddWord.nsColor
        case .removedWord: Theme.Color.diffDelWord.nsColor
        }
    }

    func color(_ fill: TranscriptFill) -> NSColor {
        switch fill {
        case .added: Theme.Color.diffAddFill.nsColor
        case .removed: Theme.Color.diffDelFill.nsColor
        case .code: Theme.Color.surfaceChrome.nsColor
        }
    }

    func font(for run: TranscriptRun) -> NSFont {
        switch (run.isBold, run.isItalic) {
        case (true, true): boldItalicFont
        case (true, false): boldFont
        case (false, true): italicFont
        case (false, false): font
        }
    }
}
