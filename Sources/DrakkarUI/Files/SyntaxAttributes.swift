import AppKit
import DrakkarCore

/// Text attributes of syntax tokens: the colour of a token's role and its style over the text's own font.
enum SyntaxAttributes {
    /// Fonts already worked out, by the font they came from and the style.
    private static var styled: [Key: NSFont] = [:]

    private struct Key: Hashable {
        let font: NSFont
        let style: SyntaxStyle
    }

    /// Returns `font` in the bold and italic of `style` at its own size, upright and regular for neither.
    static func font(_ font: NSFont, in style: SyntaxStyle) -> NSFont {
        let key = Key(font: font, style: style.intersection([.bold, .italic]))
        if let known = styled[key] { return known }
        let fonts = NSFontManager.shared
        var result = fonts.convert(font, toNotHaveTrait: .boldFontMask)
        result = fonts.convert(result, toNotHaveTrait: .italicFontMask)
        if key.style.contains(.bold) { result = fonts.convert(result, toHaveTrait: .boldFontMask) }
        if key.style.contains(.italic) { result = fonts.convert(result, toHaveTrait: .italicFontMask) }
        styled[key] = result
        return result
    }

    /// Lays the colour and style of `token` over `range` of `string`, whose fonts take the style.
    ///
    /// The text keeps its colour under a role without one (``SyntaxRole/text``).
    static func add(_ token: SyntaxToken, to string: NSMutableAttributedString, range: NSRange) {
        if let color = token.role.color { string.addAttribute(.foregroundColor, value: color.nsColor, range: range) }
        if !token.style.isDisjoint(with: [.bold, .italic]) {
            restyleFonts(of: string, in: range, style: token.style)
        }
        if token.style.contains(.underline) {
            string.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
    }

    /// Puts each font of `range` in `style`: a fallback font for an emoji keeps its face, takes only the style.
    static func restyleFonts(of string: NSMutableAttributedString, in range: NSRange, style: SyntaxStyle) {
        string.enumerateAttribute(.font, in: range) { value, run, _ in
            guard let font = value as? NSFont else { return }
            let restyled = Self.font(font, in: style)
            if restyled != font { string.addAttribute(.font, value: restyled, range: run) }
        }
    }
}
