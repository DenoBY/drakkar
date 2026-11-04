import Foundation
import Markdown

/// A piece of text of one look, in a line that is drawn natively and not as a page.
package struct MarkdownInlineRun: Sendable, Hashable {
    package var text: String
    package var isStrong = false
    package var isEmphasis = false
    package var isCode = false
    /// Where the piece links to; only a web or mail address, as nothing else has somewhere to go.
    package var link: URL?

    package init(text: String, isStrong: Bool = false, isEmphasis: Bool = false, isCode: Bool = false, link: URL? = nil)
    {
        self.text = text
        self.isStrong = isStrong
        self.isEmphasis = isEmphasis
        self.isCode = isCode
        self.link = link
    }
}

/// Reads the inline Markdown of a short text: bold, italic, code and links.
package enum MarkdownInline {
    /// Returns the runs of `text`.
    ///
    /// A line break stays one. Text that reads as anything but paragraphs (`1. Fix it` as a list) stays as written:
    /// its marks would be lost, and a short text has no blocks to show.
    package static func runs(_ text: String) -> [MarkdownInlineRun] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let document = Document(parsing: trimmed, options: [.disableSmartOpts])
        guard document.children.allSatisfy({ $0 is Paragraph }) else { return [MarkdownInlineRun(text: trimmed)] }
        var runs: [MarkdownInlineRun] = []
        for (index, paragraph) in document.children.enumerated() {
            if index > 0 { runs.append(MarkdownInlineRun(text: "\n")) }
            append(paragraph, look: MarkdownInlineRun(text: ""), to: &runs)
        }
        return runs
    }

    private static func append(_ parent: any Markup, look: MarkdownInlineRun, to runs: inout [MarkdownInlineRun]) {
        for child in parent.children {
            var inner = look
            switch child {
            case is Strong: inner.isStrong = true
            case is Emphasis: inner.isEmphasis = true
            case let link as Link: inner.link = address(of: link)
            default: break
            }
            if let text = text(of: child) {
                inner.text = text
                inner.isCode = child is InlineCode
                runs.append(inner)
            } else {
                append(child, look: inner, to: &runs)
            }
        }
    }

    /// The text of a piece with nothing inside it, `nil` for one that wraps others.
    private static func text(of markup: any Markup) -> String? {
        switch markup {
        case let text as Markdown.Text: text.string
        case let code as InlineCode: code.code
        case is SoftBreak, is LineBreak: "\n"
        case let raw as InlineHTML: raw.rawHTML
        case let image as Image: image.plainText
        default: nil
        }
    }

    private static func address(of link: Link) -> URL? {
        guard case .external(let url) = MarkdownLinkTarget.resolve(link.destination ?? "", from: "") else { return nil }
        return url
    }
}
