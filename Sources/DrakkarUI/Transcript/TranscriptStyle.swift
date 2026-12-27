import AppKit
import DrakkarCore

/// Fonts, colours and sizes of the transcript, from the theme.
///
/// The transcript is drawn in the terminal's font, so it keeps the base sizes whatever Interface font size is.
struct TranscriptStyle {
    let font: NSFont
    let boldFont: NSFont
    let italicFont: NSFont
    let boldItalicFont: NSFont
    let timeFont: NSFont
    /// The label of the strip between a diff's hunks, as Review draws it.
    let diffFoldFont: NSFont
    let charWidth: CGFloat
    let lineHeight: CGFloat
    /// From the top of a row to the baseline of its text.
    let baseline: CGFloat

    /// Width of the gutter column; also the step between text levels. 22 pt.
    static let gutterWidth = DesignTokens.Space.Base.s20 + DesignTokens.Space.Base.s2
    /// Space above a prompt card. 22 pt.
    static let promptGap = DesignTokens.Space.Base.s20 + DesignTokens.Space.Base.s2
    /// The accent bar on the left edge of the current prompt card.
    static let currentEdgeWidth = DesignTokens.Space.Base.s2
    /// The scroll bar under a table or code block wider than the view.
    static let stripBarHeight = DesignTokens.Space.Base.s4
    /// The narrowest the thumb of that scroll bar gets.
    static let stripThumbMinWidth = DesignTokens.Space.Base.s24
    /// How far a press on a fold label moves before it selects text instead of folding.
    static let dragThreshold = DesignTokens.Space.Base.s4
    /// How often a drag held past the top or bottom of the view scrolls on.
    static let autoscrollInterval: Duration = .milliseconds(50)

    init() {
        let terminal = DesignTokens.Text.terminal
        let font = terminal.nsFont
        let fonts = NSFontManager.shared
        self.font = font
        // swiftlint:disable:next font_weight_by_hand - a trait of the font the user chose
        boldFont = fonts.convert(font, toHaveTrait: .boldFontMask)
        italicFont = fonts.convert(font, toHaveTrait: .italicFontMask)
        boldItalicFont = fonts.convert(boldFont, toHaveTrait: .italicFontMask)
        timeFont = DesignTokens.Text.Base.monoSmall.nsFont
        diffFoldFont = DiffMetrics().foldFont
        charWidth = font.maximumAdvancement.width
        lineHeight = terminal.lineHeight.rounded()
        let glyphHeight = font.ascender - font.descender
        baseline = ((lineHeight - glyphHeight) / 2 + font.ascender).rounded()
    }

    func geometry(width: CGFloat) -> TranscriptGeometry {
        let timeWidth = ("00:00" as NSString).size(withAttributes: [.font: timeFont]).width
        // Review's columns at the transcript's font; there are no notes, so the numbers start at the text.
        let diff = DiffMetrics()
        var gutter = diff.gutter
        gutter.advance = charWidth
        gutter.noteColumn = 0
        return TranscriptGeometry(
            width: width,
            charWidth: charWidth,
            lineHeight: lineHeight,
            gutterWidth: Self.gutterWidth,
            paddingTop: DesignTokens.Space.Base.s12,
            paddingLeft: DesignTokens.Space.Base.s24,
            paddingRight: DesignTokens.Space.Base.s28,
            paddingBottom: DesignTokens.Space.Base.s24,
            itemGap: DesignTokens.Space.Base.s10,
            promptGap: Self.promptGap,
            cardPadding: CGSize(width: DesignTokens.Space.Base.s12, height: DesignTokens.Space.Base.s8),
            cardMarginBottom: DesignTokens.Space.Base.s8,
            cardMarkerWidth: charWidth + DesignTokens.Space.Base.s10,
            cardTimeWidth: ceil(timeWidth) + DesignTokens.Space.Base.s10,
            stripBarSpace: DesignTokens.Space.Base.s12,
            diffGutter: gutter,
            diffFoldHeight: diff.foldHeight
        )
    }

    func color(_ ink: TranscriptInk) -> NSColor {
        let token: RGBA =
            switch ink {
            case .primary: Theme.Color.textPrimary
            case .body, .terminal: Theme.Color.termForeground
            case .muted: Theme.Color.textMuted
            case .output: Theme.Color.transcriptOutput
            case .faint: Theme.Color.transcriptFaint
            case .done: Theme.Color.statusDone
            case .error: Theme.Color.statusError
            case .accent: Theme.Color.accent
            case .link: Theme.Color.accentText
            case .syntax(let role): role.color ?? Theme.Color.termForeground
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
        case .code, .command: Theme.Color.surfaceChrome.nsColor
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
