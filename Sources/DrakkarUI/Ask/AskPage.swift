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

        private static func length(_ value: Double) -> Int {
            Int(InterfaceScale.length(value))
        }

        private static func px(_ values: Double...) -> String {
            values.map { "\(length($0))px" }.joined(separator: " ")
        }
    }

    /// The page's body: the messages in order.
    ///
    /// - Parameters:
    ///   - messages: The conversation's questions and answers.
    ///   - location: The copy's files and root, which the answers' places in code link in.
    /// - Returns: The HTML of the page's root.
    static func html(of messages: [AskMessage], location: MarkdownLocation) -> String {
        var html = ""
        for message in messages {
            html += question(message)
            guard !message.answer.isEmpty else { continue }
            let answer = MarkdownHTML.render(message.answer, at: location, options: .answerFileLines, lines: .asWritten)
            html += "<div class=\"ask-a\">\(answer.html)</div>\n"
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
            + "<span class=\"ask-place\">\(MarkdownHTML.escape(place))</span></a>"
    }

    /// The file type's icon of `path`; the plain file outline for a type without one.
    private static func icon(of path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        if let type = FileType.of(name), let svg = MaterialFileIcons.svg[type] {
            return "<span class=\"ask-icon\" aria-hidden=\"true\">\(svg)</span>"
        }
        return "<span class=\"ask-icon\" aria-hidden=\"true\"><svg viewBox=\"0 0 24 24\" fill=\"none\" "
            + "stroke=\"currentColor\" stroke-width=\"\(Icon.file.strokeWidth)\" stroke-linecap=\"round\" "
            // swiftlint:disable:next icon_path_data - the page is HTML: its icon is an <svg>
            + "stroke-linejoin=\"round\"><path d=\"\(Icon.file.pathData)\"/></svg></span>"
    }

    /// The rules after the stylesheet's: the panel's surface, the question's box and chips, the answer's type.
    static var css: String {
        typealias Color = Theme.Color
        typealias Text = DesignTokens.Text
        let mono = "\"\(DesignTokens.Font.mono)\", ui-monospace, monospace"
        let radius = { (value: Double) in "\(Int(value))px" }
        return """

            #md-root, body.split #md-root { padding: \(Metrics.padding); }
            .ask-q { margin: 0 0 \(Metrics.gap)px; padding: \(Metrics.questionPadding);
              border-radius: \(radius(DesignTokens.Radius.md)); background: \(Color.surfaceChrome.css);
              border: 1px solid \(Color.borderDivider.css); \(Text.body.css) color: \(Color.textPrimary.css); }
            .ask-qt { white-space: pre-wrap; overflow-wrap: anywhere; }
            .ask-qt code { font-family: \(mono); font-size: \(Metrics.codeSize)px; padding: 0; background: none;
              color: \(Color.textPrimary.css); }
            .ask-chips { display: flex; flex-wrap: wrap; gap: \(Metrics.chipGap)px; margin-bottom: \(Metrics.chipGap)px; }
            a.ask-chip, a.ask-chip:hover { display: inline-flex; align-items: center; gap: \(Metrics.chipGap)px;
              box-sizing: border-box; height: \(Metrics.chipHeight)px; padding: \(Metrics.chipPadding);
              border-radius: \(radius(DesignTokens.Radius.xs)); border: 1px solid \(Color.borderControl.css);
              min-width: 0; max-width: 100%;
              font-family: \(mono); \(Text.monoSmall.css) color: \(Color.textBody.css); text-decoration: none; }
            .ask-place { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
            .ask-icon { display: inline-flex; flex: none; }
            .ask-icon svg { width: \(Metrics.chipIcon)px; height: \(Metrics.chipIcon)px; }
            .ask-a { margin: 0 0 \(Metrics.gap)px; font-size: \(Int(Text.body.size))px;
              line-height: \(Metrics.answerLine)px; color: \(Color.textBody.css); overflow-wrap: anywhere; }
            .ask-a > :last-child { margin-bottom: 0; }
            .ask-a p, .ask-a ul, .ask-a ol, .ask-a blockquote, .ask-a .md-table { margin: 0 0 \(Metrics.paragraphGap)px; }
            .ask-a code { font-family: \(mono); font-size: \(Metrics.codeSize)px; line-height: \(Metrics.codeLine)px;
              padding: 0; background: none; color: \(Color.textPrimary.css); }
            .ask-a a.md-path, .ask-a a.md-path:hover { color: \(Color.codeLink.css); }
            .ask-a a.md-path code { color: \(Color.codeLink.css); }
            .ask-a .md-code { margin: \(Metrics.codeGap); }
            .ask-a pre { padding: \(Metrics.codePadding); border-radius: \(radius(DesignTokens.Radius.md));
              border: 1px solid \(Color.borderDivider.css); background: \(Color.surfaceTerminal.css); }
            .ask-a pre code { font-size: \(Metrics.codeSize)px; line-height: \(Metrics.codeLine)px;
              color: \(Color.termForeground.css); }
            """
    }
}
