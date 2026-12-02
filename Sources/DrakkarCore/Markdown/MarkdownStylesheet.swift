import Foundation

/// The Markdown preview's CSS, made from the design tokens: the same colours and type as the rest of
/// the app.
package enum MarkdownStylesheet {
    /// Sizes of the preview.
    ///
    /// Text spacing follows Interface font size; the code blocks, inline code and the icon-sized parts
    /// (task box, copy button, quote edge) keep their size, as code does elsewhere.
    private enum Metrics {
        static let column = length(860)
        static let splitPadding = px(18, 24, 32)
        static let previewPadding = px(24, 32, 40)
        static let blockGap = length(14)
        static let h1Gap = px(0, 0, 14)
        static let h1Rule = length(8)
        static let h2Gap = px(26, 0, 10)
        static let h2Rule = length(6)
        static let h3Gap = px(20, 0, 8)
        static let listIndent = length(22)
        static let itemGap = length(4)
        static let quoteEdge = 3
        static let quoteIndent = length(14)
        static let box = 14
        static let boxTick = 10
        static let copyInset = 6
        static let copyWidth = 26
        static let copyHeight = 22
        static let codePadding = "9px 14px"
        static let inlineCodePadding = "1px 5px"
        static let inlineCodeSize = 12
        static let cellPadding = px(5, 12)
        static let cellLine = length(20)
        static let ruleGap = length(22)
        static let missingHeight = length(30)
        static let missingPadding = px(5, 10)
        static let emptyRise = length(72)
        /// The knob of a wide block, as thin as the app's scroller and an inset off the edge of its track.
        static let knob = Int(DesignTokens.Size.scrollerKnob)
        static let knobInset = Int(DesignTokens.Size.scrollerInset)

        /// A length at this run's Interface font size, in whole pixels.
        private static func length(_ value: Double) -> Int {
            Int(InterfaceScale.length(value))
        }

        /// CSS lengths at this run's Interface font size: `px(18, 24)` is `18px 24px` at the base size.
        private static func px(_ values: Double...) -> String {
            values.map { "\(length($0))px" }.joined(separator: " ")
        }
    }

    /// The `class` of a syntax role in fenced code.
    package static func className(of role: SyntaxRole) -> String {
        "sx-\(role.name)"
    }

    /// The `class` attribute of a token in fenced code: its role's class, then one per style.
    package static func classNames(of token: SyntaxToken) -> String {
        var names = [className(of: token.role)]
        if token.style.contains(.italic) { names.append("sx-italic") }
        if token.style.contains(.bold) { names.append("sx-bold") }
        if token.style.contains(.underline) { names.append("sx-underline") }
        return names.joined(separator: " ")
    }

    /// The broken-picture icon of the "not found" frame, 14 points, in the muted text colour.
    package static let missingImageIcon =
        "<svg width=\"14\" height=\"14\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" "
        + "stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\">"
        + "<path d=\"M5 4h14a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2zM3 16l5-5 4 4"
        + "M14 13l2-2 5 5M3 3l18 18\"/></svg>"

    /// The copy icon of the code block's button, 14 points; the path of the app's `copy` icon.
    package static let copyIcon =
        "<svg width=\"14\" height=\"14\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" "
        + "stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\">"
        + "<path d=\"M9 9h11v11H9zM5 15H4V4h11v1\"/></svg>"

    /// The whole stylesheet: page, blocks, inline elements, find matches and the empty state.
    package static var css: String {
        typealias Color = DesignTokens.Color
        typealias Text = DesignTokens.Text
        let sans = "\(DesignTokens.Font.sans), -apple-system, sans-serif"
        let mono = "\"\(DesignTokens.Font.mono)\", ui-monospace, monospace"
        let divider = Color.borderDivider.css
        // The box stands where the bullet would, its gap to the text that of the bullet.
        let boxMargin = "0 \(Metrics.listIndent - Metrics.box)px 0 -\(Metrics.listIndent)px"
        let syntax =
            SyntaxRole.allCases.compactMap { role in
                role.color.map { ".\(className(of: role)) { color: \($0.css); }" }
            } + [
                ".sx-italic { font-style: italic; }", ".sx-bold { font-weight: 700; }",
                ".sx-underline { text-decoration: underline; }",
            ]
        return """
            :root { color-scheme: dark; }
            html, body { margin: 0; padding: 0; background: \(Color.surfaceTerminal.css); }
            html { overscroll-behavior: none; }
            body { font-family: \(sans); \(Text.mdBody.css) color: \(Color.textBody.css);
              -webkit-font-smoothing: antialiased; overflow-wrap: break-word; }
            ::selection { background: \(Color.diffSelection.css); }
            #md-root { max-width: \(Metrics.column)px; margin: 0 auto; box-sizing: border-box;
              padding: \(Metrics.previewPadding); }
            body.split #md-root { padding: \(Metrics.splitPadding); }
            #md-root > :first-child { margin-top: 0; }
            h1, h2, h3, h4, h5, h6 { color: \(Color.textPrimary.css); }
            h1 { margin: \(Metrics.h1Gap); padding-bottom: \(Metrics.h1Rule)px;
              border-bottom: 1px solid \(divider); \(Text.mdH1.css) }
            h2 { margin: \(Metrics.h2Gap); padding-bottom: \(Metrics.h2Rule)px;
              border-bottom: 1px solid \(divider); \(Text.mdH2.css) }
            h3 { margin: \(Metrics.h3Gap); \(Text.title.css) }
            h4, h5, h6 { margin: \(Metrics.h3Gap); \(Text.heading.css) }
            p, blockquote, ul, ol, .md-code, .md-table { margin: 0 0 \(Metrics.blockGap)px; }
            blockquote { padding: 0 0 0 \(Metrics.quoteIndent)px;
              border-left: \(Metrics.quoteEdge)px solid \(Color.borderControl.css); color: \(Color.textMuted.css); }
            blockquote > :last-child { margin-bottom: 0; }
            ul, ol { padding-left: \(Metrics.listIndent)px; }
            li::marker { color: \(Color.textMuted.css); }
            li + li { margin-top: \(Metrics.itemGap)px; }
            li > ul, li > ol, li > p, li > .md-code, li > blockquote, li > .md-table { margin: \(Metrics.itemGap)px 0 0; }
            li.md-task { list-style: none; }
            .md-box { display: inline-flex; align-items: center; justify-content: center; box-sizing: border-box;
              width: \(Metrics.box)px; height: \(Metrics.box)px; margin: \(boxMargin); vertical-align: -2px; border-radius: \(Int(DesignTokens.Radius.xs))px;
              border: 1px solid \(Color.borderControl.css); font-size: \(Metrics.boxTick)px; font-weight: 700;
              line-height: 1; color: \(Color.backdrop.css); }
            .md-box-on { background: \(Color.accent.css); border-color: \(Color.accent.css); }
            strong { font-weight: 600; color: \(Color.textPrimary.css); }
            a { color: \(Color.accentText.css); text-decoration: none; }
            a:hover { color: \(Color.accentTextHover.css); text-decoration: underline; }
            code { font-family: \(mono); font-size: \(Metrics.inlineCodeSize)px; padding: \(Metrics.inlineCodePadding);
              border-radius: \(Int(DesignTokens.Radius.xs))px; background: \(Color.surfaceChrome.css);
              color: \(Color.textBody.css); }
            .md-path code { color: inherit; }
            .md-code { position: relative; }
            .md-copy { position: absolute; top: \(Metrics.copyInset)px; right: \(Metrics.copyInset)px;
              display: flex; align-items: center; justify-content: center; width: \(Metrics.copyWidth)px;
              height: \(Metrics.copyHeight)px; padding: 0; border: 0; border-radius: \(Int(DesignTokens.Radius.sm))px;
              background: \(Color.surfaceChrome.css); color: \(Color.textMuted.css); cursor: pointer;
              opacity: 0; user-select: none; -webkit-user-select: none; }
            .md-code:hover .md-copy, .md-copy[data-state] { opacity: 1; }
            .md-copy:hover { background: \(Color.surfaceSelected.css); color: \(Color.textPrimary.css); }
            .md-copy[data-state] { width: auto; padding: 0 \(Int(DesignTokens.Space.s8))px; \(Text.small.css) }
            .md-copy[data-state] svg { display: none; }
            .md-copy[data-state]::after { content: "Copied"; }
            pre { cursor: text; padding: \(Metrics.codePadding); border-radius: \(Int(DesignTokens.Radius.sm))px;
              background: \(Color.surfaceChrome.css); overflow-x: auto; }
            pre code { font-family: \(mono); \(Text.code.css) padding: 0; border-radius: 0; background: none;
              color: \(Color.textTerminal.css); white-space: pre; }
            \(syntax.joined(separator: "\n"))
            .md-table { overflow-x: auto; }
            table { border-collapse: collapse; font-size: \(TextStyle.number(Text.body.size))px; line-height: \(Metrics.cellLine)px; }
            th, td { padding: \(Metrics.cellPadding); border: 1px solid \(divider); white-space: nowrap; }
            th { background: \(Color.surfaceChrome.css); font-weight: \(Text.bodyStrong.weight);
              color: \(Color.textPrimary.css); }
            hr { height: 1px; margin: \(Metrics.ruleGap)px 0; border: 0; background: \(divider); }
            img { max-width: 100%; height: auto; }
            .md-missing { display: inline-flex; align-items: center; gap: \(Int(DesignTokens.Space.s8))px;
              min-height: \(Metrics.missingHeight)px; max-width: 100%; padding: \(Metrics.missingPadding); box-sizing: border-box;
              border: 1px solid \(Color.borderControl.css); border-radius: \(Int(DesignTokens.Radius.sm))px;
              \(Text.small.css) color: \(Color.textBody.css); vertical-align: middle; }
            .md-missing svg { color: \(Color.textMuted.css); flex: none; }
            .md-missing-path { font-family: \(mono); \(Text.monoSmall.css) color: \(Color.textMuted.css);
              flex: 0 1 auto; min-width: 0; max-width: 50%; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
            mark.md-hit { background: \(Color.searchMatch.css); color: inherit; border-radius: 2px; }
            mark.md-hit.md-current { background: \(Color.searchMatchCurrent.css); }
            #md-empty { position: fixed; inset: 0; display: none; flex-direction: column; align-items: center;
              justify-content: center; gap: \(Int(DesignTokens.Space.s4))px; padding-bottom: \(Metrics.emptyRise)px;
              text-align: center; }
            body.empty #md-empty { display: flex; }
            #md-empty .title { \(Text.body.css) color: \(Color.textBody.css); }
            #md-empty .hint { \(Text.small.css) color: \(Color.textMuted.css); }
            html::-webkit-scrollbar, body::-webkit-scrollbar { display: none; width: 0; height: 0; }
            ::-webkit-scrollbar { width: \(Metrics.knob + 2 * Metrics.knobInset)px;
              height: \(Metrics.knob + 2 * Metrics.knobInset)px; background: transparent; }
            ::-webkit-scrollbar-thumb { border-radius: \(Metrics.knob)px; border: \(Metrics.knobInset)px solid transparent;
              background-clip: padding-box; background-color: \(Color.scrollerKnob.css); }
            ::-webkit-scrollbar-corner { background: transparent; }
            """
    }
}

extension RGBA {
    /// The colour in CSS: `#RRGGBB`, or `rgba(…)` when it is see-through.
    package var css: String {
        guard alpha < 1 else { return hexString }
        let components = [red, green, blue].map { String(Int(($0 * 255).rounded())) }
        return "rgba(\(components.joined(separator: ", ")), \(alpha))"
    }
}

extension TextStyle {
    /// Size, line height and weight as CSS declarations.
    package var css: String {
        "font-size: \(Self.number(size))px; line-height: \(Self.number(lineHeight))px; font-weight: \(weight);"
    }

    fileprivate static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}
