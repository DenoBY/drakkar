import Foundation
import Markdown

/// A Markdown file rendered for the preview.
package struct MarkdownPage: Sendable, Hashable {
    /// The body's HTML.
    ///
    /// Blocks carry `data-line`, the one-based source line they start at, so the preview can
    /// scroll with the source.
    package var html: String
    /// Number of lines in the source, for the end of the scroll map.
    package var lineCount: Int
    /// True when the file has nothing but white space.
    package var isEmpty: Bool

    package init(html: String, lineCount: Int, isEmpty: Bool) {
        self.html = html
        self.lineCount = lineCount
        self.isEmpty = isEmpty
    }
}

/// Where the Markdown file being rendered lives in its copy.
package struct MarkdownLocation: Sendable, Hashable {
    /// Path of the file relative to the copy's root.
    package var path: String
    /// Files of the copy relative to its root; a link to a path not among them says "not found".
    /// `nil` when the list is not known yet: no link says so.
    package var files: [String]?
    /// The copy's absolute root, for the paths an agent's answer writes from `/`
    /// (``MarkdownLinkOptions/answerFileLines``); `nil` when not known.
    package var root: String?

    package init(path: String, files: [String]? = nil, root: String? = nil) {
        self.path = path
        self.files = files
        self.root = root
    }

    /// Folder of the file in its copy: empty at the root, else ending with `/`.
    package var directory: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[...slash])
    }
}

/// How the renderer reads the lines of its text.
package enum MarkdownLines: Sendable {
    /// By CommonMark, as a file is written: a single line break is a space, an indented line after a blank one is code.
    case commonMark
    /// As an agent's text is written, line by line: a single line break stays one, an indented line is text with
    /// its indent gone. Code in fences stays code.
    case asWritten
}

/// Turns Markdown (CommonMark with GitHub's tables, task lists and strikethrough) into the
/// preview's HTML.
///
/// Text is escaped; raw HTML of the file is passed through, since the preview runs no script of
/// the document and loads nothing from the network. Fenced code is coloured by
/// ``SyntaxHighlighter`` with `sx-*` classes the stylesheet maps to the `syntax-*` tokens.
package enum MarkdownHTML {
    /// Renders `text`, a file at `location`.
    ///
    /// - Parameters:
    ///   - text: The Markdown source.
    ///   - location: Where the file lives in its copy.
    ///   - options: What to link besides the links the text writes; none for a file of Files.
    ///   - lines: How to read its lines.
    /// - Returns: The page.
    package static func render(
        _ text: String,
        at location: MarkdownLocation,
        options: MarkdownLinkOptions = [],
        lines: MarkdownLines = .commonMark
    ) -> MarkdownPage {
        let lineCount = text.reduce(into: 1) { count, character in
            if character == "\n" || character == "\r\n" { count += 1 }
        }
        guard !text.allSatisfy(\.isWhitespace) else {
            return MarkdownPage(html: "", lineCount: lineCount, isEmpty: true)
        }
        let document: Document
        var writer = MarkdownHTMLWriter(location: location, options: options)
        switch lines {
        case .commonMark:
            document = Document(parsing: text, options: [.disableSmartOpts])
        case .asWritten:
            document = documentWithoutIndentedCode(text)
            writer.softBreak = "<br>\n"
        }
        writer.blocks(of: document)
        return MarkdownPage(html: writer.html, lineCount: lineCount, isEmpty: false)
    }

    /// Parses `text`, taking the indent off the lines CommonMark would read as code.
    private static func documentWithoutIndentedCode(_ text: String) -> Document {
        let document = Document(parsing: text, options: [.disableSmartOpts])
        var lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
            .map(String.init)
        var changed = false
        func look(in parent: any Markup) {
            for child in parent.children {
                guard let code = child as? CodeBlock else {
                    look(in: child)
                    continue
                }
                guard let range = code.range, !isFenced(range, in: lines) else { continue }
                // cmark's column stands after the code's own indent of 4: what is before that is the blocks around it.
                let around = max(0, range.lowerBound.column - 5)
                let last = min(range.upperBound.line - 1, lines.count - 1)
                for line in stride(from: range.lowerBound.line - 1, through: last, by: 1) {
                    let text = lines[line]
                    let start =
                        text.utf8.index(text.startIndex, offsetBy: around, limitedBy: text.endIndex) ?? text.endIndex
                    lines[line] = String(text[..<start]) + text[start...].drop { $0 == " " || $0 == "\t" }
                }
                changed = true
            }
        }
        look(in: document)
        return changed ? Document(parsing: lines.joined(separator: "\n"), options: [.disableSmartOpts]) : document
    }

    /// Whether the code block at `range` starts with a fence, not with an indent.
    private static func isFenced(_ range: SourceRange, in lines: [String]) -> Bool {
        guard lines.indices.contains(range.lowerBound.line - 1) else { return true }
        let start = lines[range.lowerBound.line - 1].utf8.dropFirst(range.lowerBound.column - 1)
        return start.starts(with: "```".utf8) || start.starts(with: "~~~".utf8)
    }

    /// Escapes text for HTML content and attribute values.
    package static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }

    /// The anchor GitHub gives a heading: lowercased, punctuation dropped, spaces as hyphens.
    package static func slug(_ heading: String) -> String {
        var slug = ""
        for character in heading.lowercased() {
            if character.isLetter || character.isNumber || character == "-" || character == "_" {
                slug.append(character)
            } else if character == " " {
                slug.append("-")
            }
        }
        return slug
    }
}

/// The renderer's walk over the parsed document.
private struct MarkdownHTMLWriter {
    let location: MarkdownLocation
    let options: MarkdownLinkOptions
    var html = ""
    /// What a single line break of the text becomes.
    var softBreak = "\n"
    private var slugs: [String: Int] = [:]
    private var columnAlignments: [Table.ColumnAlignment?] = []
    private var existingFiles: Set<String>?

    init(location: MarkdownLocation, options: MarkdownLinkOptions) {
        self.location = location
        self.options = options
    }

    // MARK: - Blocks

    mutating func blocks(of parent: any Markup) {
        for child in parent.children { block(child) }
    }

    mutating func block(_ markup: any Markup) {
        let line = lineAttribute(markup)
        switch markup {
        case let heading as Heading:
            let id = uniqueSlug(MarkdownHTML.slug(heading.plainText))
            html += "<h\(heading.level) id=\"\(MarkdownHTML.escape(id))\"\(line)>"
            inlines(of: heading)
            html += "</h\(heading.level)>\n"
        case let paragraph as Paragraph:
            html += "<p\(line)>"
            inlines(of: paragraph)
            html += "</p>\n"
        case let quote as BlockQuote:
            html += "<blockquote\(line)>\n"
            blocks(of: quote)
            html += "</blockquote>\n"
        case let list as any ListItemContainer:
            self.list(list, line: line)
        case let code as CodeBlock:
            codeBlock(code, line: line)
        case let table as Table:
            self.table(table, line: line)
        case is ThematicBreak:
            html += "<hr\(line)>\n"
        case let raw as HTMLBlock:
            html += raw.rawHTML
        default:
            // Directives and Doxygen commands are not parsed; anything else keeps its text.
            blocks(of: markup)
        }
    }

    private mutating func list(_ list: any ListItemContainer, line: String) {
        if let ordered = list as? OrderedList {
            let start = ordered.startIndex == 1 ? "" : " start=\"\(ordered.startIndex)\""
            html += "<ol\(start)\(line)>\n"
        } else {
            html += "<ul\(line)>\n"
        }
        for item in list.listItems { listItem(item) }
        html += list is OrderedList ? "</ol>\n" : "</ul>\n"
    }

    /// A list item: a task box for `[ ]` and `[x]`; the first paragraph sits on the marker's line.
    private mutating func listItem(_ item: ListItem) {
        let line = lineAttribute(item)
        if let checkbox = item.checkbox {
            let checked = checkbox == .checked
            html += "<li class=\"md-task\"\(line)>"
            html += "<span class=\"md-box\(checked ? " md-box-on" : "")\" role=\"checkbox\" "
            html += "aria-checked=\"\(checked)\" aria-readonly=\"true\" "
            html += "title=\"Read-only: edit [ ] in the source\">\(checked ? "✓" : "")</span>"
        } else {
            html += "<li\(line)>"
        }
        for (index, child) in item.children.enumerated() {
            if index == 0, let paragraph = child as? Paragraph {
                inlines(of: paragraph)
                html += "\n"
            } else {
                block(child)
            }
        }
        html += "</li>\n"
    }

    private mutating func codeBlock(_ code: CodeBlock, line: String) {
        var source = code.code
        if source.hasSuffix("\n") { source.removeLast() }
        let tag = code.language?.split(separator: " ").first.map(String.init)
        html += "<div class=\"md-code\"><pre\(line)><code>"
        if let tag, let language = SyntaxLanguage.forFenceTag(tag) {
            html += Self.highlighted(source, language: language)
        } else {
            html += MarkdownHTML.escape(source)
        }
        html += "</code></pre>"
        // The source travels in the button so a click copies it exactly, not the coloured markup.
        html += "<button class=\"md-copy\" type=\"button\" aria-label=\"Copy code\" title=\"Copy\" "
        html += "data-md-copy=\"\(MarkdownHTML.escape(source))\">\(MarkdownStylesheet.copyIcon)</button></div>\n"
    }

    /// The code with each token in a `span` of its role's and its style's classes.
    private static func highlighted(_ source: String, language: SyntaxLanguage) -> String {
        let text = source as NSString
        var out = ""
        var position = 0
        for token in SyntaxHighlighter.tokens(inExcerpt: source, language: language) {
            if token.range.lowerBound > position {
                out += MarkdownHTML.escape(text.substring(with: NSRange(position..<token.range.lowerBound)))
            }
            let piece = MarkdownHTML.escape(text.substring(with: NSRange(token.range)))
            out += "<span class=\"\(MarkdownStylesheet.classNames(of: token))\">\(piece)</span>"
            position = token.range.upperBound
        }
        if position < text.length {
            out += MarkdownHTML.escape(text.substring(from: position))
        }
        return out
    }

    /// A table in a box of its own that scrolls sideways when the table is wider than the column.
    private mutating func table(_ table: Table, line: String) {
        columnAlignments = table.columnAlignments
        html += "<div class=\"md-table\"\(line)><table>\n<thead>\n<tr>"
        cells(of: table.head, tag: "th")
        html += "</tr>\n</thead>\n"
        if !table.body.isEmpty {
            html += "<tbody>\n"
            for row in table.body.rows {
                html += "<tr\(lineAttribute(row))>"
                cells(of: row, tag: "td")
                html += "</tr>\n"
            }
            html += "</tbody>\n"
        }
        html += "</table></div>\n"
    }

    private mutating func cells(of row: any Markup, tag: String) {
        for (column, child) in row.children.enumerated() {
            guard let cell = child as? Table.Cell, cell.colspan > 0, cell.rowspan > 0 else { continue }
            var attributes = ""
            if column < columnAlignments.count, let alignment = columnAlignments[column] {
                let value =
                    switch alignment {
                    case .left: "left"
                    case .center: "center"
                    case .right: "right"
                    }
                attributes += " style=\"text-align: \(value)\""
            }
            if cell.colspan > 1 { attributes += " colspan=\"\(cell.colspan)\"" }
            if cell.rowspan > 1 { attributes += " rowspan=\"\(cell.rowspan)\"" }
            html += "<\(tag)\(attributes)>"
            inlines(of: cell)
            html += "</\(tag)>"
        }
    }

    // MARK: - Inlines

    private mutating func inlines(of parent: any Markup) {
        for child in parent.children { inline(child) }
    }

    private mutating func inline(_ markup: any Markup) {
        if let tag = Self.tag(of: markup) {
            html += "<\(tag)>"
            inlines(of: markup)
            html += "</\(tag)>"
            return
        }
        switch markup {
        case let text as Markdown.Text:
            if options.contains(.answerFileLines) {
                linkingReferences(in: text.string)
            } else {
                html += MarkdownHTML.escape(text.string)
            }
        case let code as InlineCode:
            inlineCode(code.code)
        case let link as Link:
            self.link(link)
        case let image as Image:
            self.image(image)
        case let raw as InlineHTML:
            html += raw.rawHTML
        case is LineBreak:
            html += "<br>\n"
        case is SoftBreak:
            html += softBreak
        default:
            inlines(of: markup)
        }
    }

    /// The tag of an element that only wraps its children: `em`, `strong`, `del`.
    private static func tag(of markup: any Markup) -> String? {
        switch markup {
        case is Emphasis: "em"
        case is Strong: "strong"
        case is Strikethrough: "del"
        default: nil
        }
    }

    /// Inline code; a file the code names is a link to it with ``MarkdownLinkOptions/fileLines`` or
    /// ``MarkdownLinkOptions/answerFileLines``.
    private mutating func inlineCode(_ code: String) {
        let escaped = MarkdownHTML.escape(code)
        if options.contains(.answerFileLines) {
            guard let reference = FileReference(answer: code, inCopyAt: location.root), exists(reference.path) else {
                html += "<code>\(escaped)</code>"
                return
            }
            return fileLink(reference, href: reference.written, text: code)
        }
        guard options.contains(.fileLines), let reference = FileReference(code) else {
            html += "<code>\(escaped)</code>"
            return
        }
        fileLink(reference, href: code, text: code)
    }

    /// A link to `reference` that shows `text` as code.
    private mutating func fileLink(_ reference: FileReference, href: String, text: String) {
        var attributes = " class=\"md-path\" href=\"\(MarkdownHTML.escape(href))\""
        if let hint = linkHint(.fileLine(reference)) {
            attributes += " title=\"\(MarkdownHTML.escape(hint))\""
        }
        html += "<a\(attributes)><code>\(MarkdownHTML.escape(text))</code></a>"
    }

    /// Text of an answer, each bare `path:line` of a file the copy lists a link to it.
    private mutating func linkingReferences(in text: String) {
        guard location.files != nil else {
            html += MarkdownHTML.escape(text)
            return
        }
        var plainStart = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else {
                index = text.index(after: index)
                continue
            }
            let wordEnd = text[index...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            let word = text[index..<wordEnd]
            let start = word.firstIndex { !Self.openers.contains($0) } ?? word.endIndex
            let end = word[start...].lastIndex { !Self.closers.contains($0) }.map { word.index(after: $0) } ?? start
            let written = String(word[start..<end])
            if written.contains(":"), let reference = FileReference(answer: written, inCopyAt: location.root),
                reference.line != nil, exists(reference.path)
            {
                html += MarkdownHTML.escape(String(text[plainStart..<start]))
                fileLink(reference, href: reference.written, text: written)
                plainStart = end
            }
            index = wordEnd
        }
        html += MarkdownHTML.escape(String(text[plainStart...]))
    }

    /// What may stand before a bare reference in text, as `(conn.py:52)`.
    private static let openers: Set<Character> = ["(", "[", "{", "<", "\"", "'", "“", "‘"]
    /// What may follow a bare reference in text, as `conn.py:52).`.
    private static let closers: Set<Character> = [
        ")", "]", "}", ">", ".", ",", ";", ":", "!", "?", "\"", "'", "”", "’",
    ]

    private mutating func link(_ link: Link) {
        let destination = link.destination ?? ""
        let target = MarkdownLinkTarget.resolve(destination, from: location.directory, options: options)
        guard isLinked(target) else {
            inlines(of: link)
            return
        }
        var attributes = " href=\"\(MarkdownHTML.escape(destination))\""
        if let hint = linkHint(target) {
            attributes += " title=\"\(MarkdownHTML.escape(hint))\""
        }
        html += "<a\(attributes)>"
        inlines(of: link)
        html += "</a>"
    }

    /// Whether the options leave a link to `target` a link.
    private func isLinked(_ target: MarkdownLinkTarget) -> Bool {
        guard options.contains(.listedFilesOnly) else { return true }
        switch target {
        case .file(let path, _): return location.files?.contains(path) == true
        case .blocked: return false
        case .external, .anchor, .fileLine: return true
        }
    }

    /// The tooltip of a link: where it goes and what a click does.
    private mutating func linkHint(_ target: MarkdownLinkTarget) -> String? {
        switch target {
        case .external(let url):
            return url.absoluteString + " · opens in your browser"
        case .file(let path, _):
            return exists(path) ? "Opens \(path) in the editor" : "\(path) · not found"
        case .fileLine(let reference):
            guard exists(reference.path) else { return "\(reference.path) · not found" }
            return "Opens \(reference.path)\(reference.line.map { " at line \($0)" } ?? "") in the editor"
        case .anchor, .blocked:
            return nil
        }
    }

    /// Whether a file or a folder of that path is in the copy; true while the list is unknown.
    ///
    /// The files and their folders are gathered on the first link, so every link after it is one lookup.
    private mutating func exists(_ path: String) -> Bool {
        guard let files = location.files else { return true }
        if existingFiles == nil { existingFiles = Self.filesAndFolders(files) }
        return existingFiles?.contains(path) == true
    }

    /// `files` with every folder above them, without a trailing `/`.
    private static func filesAndFolders(_ files: [String]) -> Set<String> {
        var paths = Set<String>()
        for file in files {
            paths.insert(file)
            var folder = file[...]
            while let slash = folder.lastIndex(of: "/") {
                folder = folder[..<slash]
                // A folder already there came with all of its own folders.
                guard paths.insert(String(folder)).inserted else { break }
            }
        }
        return paths
    }

    /// An image of the copy or from an https address, or the quiet frame for any other.
    private mutating func image(_ image: Image) {
        let source = image.source ?? ""
        let alt = image.plainText
        if source.lowercased().hasPrefix("data:image/") {
            html += "<img src=\"\(MarkdownHTML.escape(source))\" alt=\"\(MarkdownHTML.escape(alt))\">"
            return
        }
        switch MarkdownLinkTarget.resolve(source, from: location.directory) {
        case .file(let path, _):
            // From the copy's root: the page's base URL is the file's folder in the copy.
            let encoded = path.addingPercentEncoding(withAllowedCharacters: Self.pathCharacters) ?? path
            var attributes = " src=\"/\(MarkdownHTML.escape(encoded))\""
            attributes += " alt=\"\(MarkdownHTML.escape(alt))\" data-md-path=\"\(MarkdownHTML.escape(path))\""
            if let title = image.title, !title.isEmpty {
                attributes += " title=\"\(MarkdownHTML.escape(title))\""
            }
            html += "<img\(attributes)>"
        case .external(let url) where url.scheme?.lowercased() == "https":
            // `data-md-external` tells the page's frame for a failed load that it came from the network.
            var attributes = " src=\"\(MarkdownHTML.escape(url.absoluteString))\""
            attributes += " alt=\"\(MarkdownHTML.escape(alt))\" data-md-external"
            if let title = image.title, !title.isEmpty {
                attributes += " title=\"\(MarkdownHTML.escape(title))\""
            }
            html += "<img\(attributes)>"
        case .external:
            html += Self.missingImage(alt: alt, path: source, reason: "not loaded")
        case .anchor, .fileLine, .blocked:
            html += Self.missingImage(alt: alt, path: source, reason: "not found")
        }
    }

    /// Characters a path keeps in a URL; `?` and `#` would start a query or a fragment.
    private static let pathCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#"))

    /// The frame that stands for an image that is not shown: alt text, path and why.
    static func missingImage(alt: String, path: String, reason: String) -> String {
        let label = MarkdownHTML.escape(alt.isEmpty ? "Image" : alt)
        let shown = MarkdownHTML.escape(path)
        let hint =
            reason == "not loaded"
            ? "Only images over https are loaded" : "\(shown) is not in this copy"
        return "<span class=\"md-missing\" role=\"img\" aria-label=\"\(label): image \(reason)\" title=\"\(hint)\">"
            + MarkdownStylesheet.missingImageIcon
            + "\(label)<span class=\"md-missing-path\">\(shown) · \(reason)</span></span>"
    }

    // MARK: - Source map

    private func lineAttribute(_ markup: any Markup) -> String {
        guard let line = markup.range?.lowerBound.line else { return "" }
        return " data-line=\"\(line)\""
    }

    /// The slug, with `-1`, `-2`… for a heading that repeats one before it, as GitHub does.
    private mutating func uniqueSlug(_ slug: String) -> String {
        let count = slugs[slug, default: 0]
        slugs[slug] = count + 1
        return count == 0 ? slug : "\(slug)-\(count)"
    }
}
