import DrakkarCore
import DrakkarModel

/// A conversation as the Ask panel's page shows it: each question in its box with the chips of the code it went with,
/// then its answer in Markdown, the places in code of the answer links to them.
enum AskPage {
    /// Sizes of the page, as the panel's design draws them.
    private enum Metrics {
        static let padding = px(12, 14, 0)
        static let gap = length(14)
        static let questionPadding = px(8, 10)
        static let chipGap = Int(AskMetrics.chipGap)
        static let chipHeight = Int(AskMetrics.chipHeight)
        static let chipPadding = "0 \(Int(AskMetrics.chipPadding))px"
        static let chipIcon = Int(AskMetrics.chipIcon)
        static let paragraphGap = length(8)
        static let answerLine = length(20)
        static let codeSize = 12
        static let codeLine = 18
        static let codePadding = "7px 10px"
        static let codeGap = px(2, 0, 8)
        static let caretWidth = 7
        static let caretHeight = 14
        static let caretGap = 2
        /// How far the caret sits below the text's baseline.
        static let caretDrop = 2

        private static func length(_ value: Double) -> Int {
            Int(InterfaceScale.length(value))
        }

        private static func px(_ values: Double...) -> String {
            values.map { "\(length($0))px" }.joined(separator: " ")
        }
    }

    /// The page's body: the messages in order; while `answering`, the last answer ends in a caret.
    ///
    /// - Parameters:
    ///   - messages: The conversation's questions and answers.
    ///   - answering: Whether the last answer is still being written.
    ///   - location: The copy's files and root, which the answers' places in code link in.
    /// - Returns: The HTML of the page's root.
    static func html(of messages: [AskMessage], answering: Bool, location: MarkdownLocation) -> String {
        var html = ""
        for (index, message) in messages.enumerated() {
            html += question(message)
            var answer =
                message.answer.isEmpty
                ? ""
                : MarkdownHTML.render(message.answer, at: location, options: .answerFileLines, lines: .asWritten).html
            if answering, index == messages.count - 1 { answer = withCaret(answer) }
            guard !answer.isEmpty else { continue }
            html += "<div class=\"ask-a\">\(answer)</div>\n"
        }
        return html
    }

    /// A question's box: its chips, then what was typed.
    static func question(_ message: AskMessage) -> String {
        let chips = message.chips.map(chip).joined()
        let row = chips.isEmpty ? "" : "<div class=\"ask-chips\">\(chips)</div>"
        return "<div class=\"ask-q\">\(row)<div class=\"ask-qt\">\(typed(message.question))</div></div>\n"
    }

    /// What was typed, escaped, a run between backticks in code type; a backtick left open stays as typed.
    static func typed(_ text: String) -> String {
        let parts = text.split(separator: "`", omittingEmptySubsequences: false).map { MarkdownHTML.escape(String($0)) }
        var html = ""
        for (index, part) in parts.enumerated() {
            if index.isMultiple(of: 2) {
                html += part
            } else {
                html += index < parts.count - 1 ? "<code>\(part)</code>" : "`" + part
            }
        }
        return html
    }

    /// A sent chip: a link to its code, its file's icon and its place.
    static func chip(_ chip: AskChip) -> String {
        let reference = FileReference(path: chip.path, line: chip.lines?.lowerBound)
        let place = AskPanelText.place(of: chip)
        let whole = chip.lines.map { "\(chip.path):\($0.lowerBound)–\($0.upperBound)" } ?? chip.path
        return "<a class=\"ask-chip\" href=\"\(MarkdownHTML.escape(reference.written))\" "
            + "title=\"\(MarkdownHTML.escape(whole))\">\(icon(of: chip.path))"
            + "<span>\(MarkdownHTML.escape(place))</span></a>"
    }

    /// The file type's icon of `path`; the plain file outline for a type without one.
    private static func icon(of path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        if let type = FileType.of(name), let svg = MaterialFileIcons.svg[type] {
            return "<span class=\"ask-icon\" aria-hidden=\"true\">\(svg)</span>"
        }
        return "<span class=\"ask-icon\" aria-hidden=\"true\"><svg viewBox=\"0 0 24 24\" fill=\"none\" "
            + "stroke=\"currentColor\" stroke-width=\"\(Icon.file.strokeWidth)\" stroke-linecap=\"round\" "
            + "stroke-linejoin=\"round\"><path d=\"\(Icon.file.pathData)\"/></svg></span>"
    }

    /// The answer so far with the caret at the end of its last line.
    private static func withCaret(_ answer: String) -> String {
        let caret = "<span class=\"ask-caret\"></span>"
        let end = "</p>\n"
        guard answer.hasSuffix(end) else { return answer + caret }
        return String(answer.dropLast(end.count)) + caret + end
    }

    /// The rules after the stylesheet's: the panel's surface, the question's box and chips, the answer's type.
    static var css: String {
        typealias Color = DesignTokens.Color
        typealias Text = DesignTokens.Text
        let mono = "\"\(DesignTokens.Font.mono)\", ui-monospace, monospace"
        let radius = { (value: Double) in "\(Int(value))px" }
        return """

            #md-root, body.split #md-root { padding: \(Metrics.padding); }
            .ask-q { margin: 0 0 \(Metrics.gap)px; padding: \(Metrics.questionPadding);
              border-radius: \(radius(DesignTokens.Radius.md)); background: \(Color.surfaceChrome.css);
              border: 1px solid \(Color.borderDivider.css); \(Text.body.css) color: \(Color.textPrimary.css); }
            .ask-qt { white-space: pre-wrap; }
            .ask-qt code { font-family: \(mono); font-size: \(Metrics.codeSize)px; padding: 0; background: none;
              color: \(Color.textPrimary.css); }
            .ask-chips { display: flex; flex-wrap: wrap; gap: \(Metrics.chipGap)px; margin-bottom: \(Metrics.chipGap)px; }
            a.ask-chip, a.ask-chip:hover { display: inline-flex; align-items: center; gap: \(Metrics.chipGap)px;
              box-sizing: border-box; height: \(Metrics.chipHeight)px; padding: \(Metrics.chipPadding);
              border-radius: \(radius(DesignTokens.Radius.xs)); border: 1px solid \(Color.borderControl.css);
              font-family: \(mono); \(Text.monoSmall.css) color: \(Color.textBody.css); text-decoration: none; }
            .ask-icon { display: inline-flex; flex: none; }
            .ask-icon svg { width: \(Metrics.chipIcon)px; height: \(Metrics.chipIcon)px; }
            .ask-a { margin: 0 0 \(Metrics.gap)px; font-size: \(Int(Text.body.size))px;
              line-height: \(Metrics.answerLine)px; color: \(Color.textBody.css); }
            .ask-a > :last-child { margin-bottom: 0; }
            .ask-a p, .ask-a ul, .ask-a ol, .ask-a blockquote, .ask-a .md-table { margin: 0 0 \(Metrics.paragraphGap)px; }
            .ask-a code { font-family: \(mono); font-size: \(Metrics.codeSize)px; line-height: \(Metrics.codeLine)px;
              padding: 0; background: none; color: \(Color.textPrimary.css); }
            .ask-a a.md-path, .ask-a a.md-path:hover { color: \(Color.codeLink.css); }
            .ask-a a.md-path code { color: \(Color.codeLink.css); white-space: nowrap; }
            .ask-a .md-code { margin: \(Metrics.codeGap); }
            .ask-a pre { padding: \(Metrics.codePadding); border-radius: \(radius(DesignTokens.Radius.md));
              border: 1px solid \(Color.borderDivider.css); background: \(Color.surfaceTerminal.css); }
            .ask-a pre code { font-size: \(Metrics.codeSize)px; line-height: \(Metrics.codeLine)px;
              color: \(Color.termForeground.css); }
            .ask-caret { display: inline-block; width: \(Metrics.caretWidth)px; height: \(Metrics.caretHeight)px;
              margin-left: \(Metrics.caretGap)px; vertical-align: -\(Metrics.caretDrop)px;
              background: \(Color.textBody.css); animation: ask-blink 1s steps(1) infinite; }
            @keyframes ask-blink { 50% { opacity: 0; } }
            @media (prefers-reduced-motion: reduce) { .ask-caret { animation: none; } }
            """
    }
}
