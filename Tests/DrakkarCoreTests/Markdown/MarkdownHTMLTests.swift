import DrakkarCore
import DrakkarModel
import Foundation
import Testing

struct MarkdownHTMLTests {
    private func render(_ text: String, path: String = "README.md", files: [String]? = nil) -> MarkdownPage {
        MarkdownHTML.render(text, at: MarkdownLocation(path: path, files: files))
    }

    @Test("Blocks carry the source line they start at")
    func sourceMap() {
        let page = render(
            """
            # Drakkar

            A native app.

            - one
            - two

            ```
            code
            ```

            ---
            """
        )
        #expect(page.html.contains("<h1 id=\"drakkar\" data-line=\"1\">Drakkar</h1>"))
        #expect(page.html.contains("<p data-line=\"3\">A native app.</p>"))
        #expect(page.html.contains("<ul data-line=\"5\">"))
        #expect(page.html.contains("<li data-line=\"6\">two"))
        #expect(page.html.contains("<pre data-line=\"8\"><code>code</code></pre><button"))
        #expect(page.html.contains("<hr data-line=\"12\">"))
        #expect(page.lineCount == 12)
        #expect(!page.isEmpty)
    }

    @Test("An empty or blank file is empty")
    func empty() {
        #expect(render("").isEmpty)
        #expect(render("  \n\n").isEmpty)
        #expect(render("").html.isEmpty)
    }

    @Test("Text and inline code are escaped; raw HTML passes through")
    func escaping() {
        let page = render("a <b>bold</b> & `<x>` \"q\"\n\n<div align=\"center\">hi</div>\n")
        #expect(page.html.contains("a <b>bold</b> &amp; <code>&lt;x&gt;</code> &quot;q&quot;"))
        #expect(page.html.contains("<div align=\"center\">hi</div>"))
    }

    // MARK: - Lines as written

    private static let report = """
        Срочно: 1 · Не срочно: 13

        ПРОД
        🔴 Срочно
        П1. [сервер] MySQL прода открыт в интернет (идёт сейчас)
            MySQL слушает 0.0.0.0:3306, файрвол выключен.
            → Закрыть 3306 снаружи.

            Отдельным абзацем с отступом, **жирно** и `код`.
            И следующей строкой.
        """

    private static func asWritten(_ text: String) -> String {
        MarkdownHTML.render(text, at: MarkdownLocation(path: "item.md"), lines: .asWritten).html
    }

    @Test("In a report a line stays a line, and an indented line is text and not code")
    func reportKeepsLines() {
        let html = Self.asWritten(Self.report)
        #expect(html.contains("ПРОД<br>\n🔴 Срочно<br>\nП1. [сервер] MySQL прода открыт в интернет (идёт сейчас)<br>\n"))
        #expect(html.contains("MySQL слушает 0.0.0.0:3306, файрвол выключен.<br>\n→ Закрыть 3306 снаружи.</p>"))
        #expect(!html.contains("md-code"))
        #expect(!html.contains("<pre"))
        #expect(html.contains("Отдельным абзацем с отступом, <strong>жирно</strong> и <code>код</code>.<br>\n"))
    }

    @Test("A file keeps CommonMark: the same text joins its lines and has its code block")
    func fileKeepsCommonMark() {
        let html = render(Self.report).html
        #expect(!html.contains("<br>"))
        #expect(html.contains("ПРОД\n🔴 Срочно\n"))
        #expect(html.contains("md-code"))
    }

    @Test("Fenced PHP without its opening tag is coloured as code")
    func fencedPHP() {
        let html = render("```php\n    return $this->sum;\n```").html
        #expect(html.contains("<span class=\"sx-keyword\">return</span>"))
    }

    @Test("In a report fenced code stays code, with its lines and its indent")
    func reportKeepsFences() {
        let html = Self.asWritten("Смотри:\n```\n    a\nb\n```\nдальше\n\n~~~\n    c\n~~~\n")
        #expect(html.contains("<code>    a\nb</code>"))
        #expect(html.contains("<code>    c</code>"))
        #expect(html.contains("дальше</p>"))
    }

    @Test("In a report an indented line stays in its list or quote, and a deeper indent is text too")
    func reportIndentsInBlocks() {
        let list = Self.asWritten("- one\n\n      still one\n      and more\n- two\n")
        #expect(list.contains("still one<br>\nand more</p>"))
        #expect(list.components(separatedBy: "<li").count == 3)
        #expect(!list.contains("<pre"))

        #expect(Self.asWritten("> quote\n>\n>     quoted\n").contains("<blockquote"))
        #expect(!Self.asWritten("> quote\n>\n>     quoted\n").contains("<pre"))
        #expect(!Self.asWritten("top\n\n        deep\n\n\ttab\n").contains("<pre"))
    }

    @Test("In a report a nested list stays nested")
    func reportNestedList() {
        let html = Self.asWritten("- a\n    - b\n")
        #expect(html.components(separatedBy: "<ul").count == 3)
    }

    @Test("Inline Markdown of a short text: bold, italic, code and only links that go somewhere")
    func inlineRuns() {
        #expect(
            MarkdownInline.runs("**Деньги** и `code`, *важно*\nещё [сайт](https://example.com) [файл](a.md)")
                == [
                    MarkdownInlineRun(text: "Деньги", isStrong: true),
                    MarkdownInlineRun(text: " и "),
                    MarkdownInlineRun(text: "code", isCode: true),
                    MarkdownInlineRun(text: ", "),
                    MarkdownInlineRun(text: "важно", isEmphasis: true),
                    MarkdownInlineRun(text: "\n"),
                    MarkdownInlineRun(text: "ещё "),
                    MarkdownInlineRun(text: "сайт", link: URL(string: "https://example.com")),
                    MarkdownInlineRun(text: " "),
                    MarkdownInlineRun(text: "файл"),
                ]
        )
        #expect(MarkdownInline.runs("1. Fix it") == [MarkdownInlineRun(text: "1. Fix it")])
        #expect(MarkdownInline.runs("  ").isEmpty)
    }

    @Test("With file-line links, inline code that names a file is a link to it at its line")
    func fileLineLinks() {
        let text =
            "Watch `Sources/Git/RefWatcher.swift:42` and `README.md:3`, read `docs/setup.md`; `value.count` stays."
        let page = MarkdownHTML.render(text, at: MarkdownLocation(path: ""), options: .fileLines)
        #expect(
            page.html.contains(
                "<a class=\"md-path\" href=\"Sources/Git/RefWatcher.swift:42\" "
                    + "title=\"Opens Sources/Git/RefWatcher.swift at line 42 in the editor\">"
                    + "<code>Sources/Git/RefWatcher.swift:42</code></a>"
            )
        )
        #expect(page.html.contains("title=\"Opens README.md at line 3 in the editor\"><code>README.md:3</code></a>"))
        #expect(page.html.contains("title=\"Opens docs/setup.md in the editor\"><code>docs/setup.md</code></a>"))
        #expect(page.html.contains(" <code>value.count</code> "))
        #expect(MarkdownStylesheet.css.contains(".md-path code { color: inherit; }"))
    }

    @Test("Without file-line links, a path with a line is plain inline code, as in the editor")
    func fileLinesOffByDefault() {
        let page = render("Watch `Sources/Git/RefWatcher.swift:42` and [r](README.md:3).")
        #expect(page.html.contains("Watch <code>Sources/Git/RefWatcher.swift:42</code> and "))
        #expect(!page.html.contains("md-path"))
        #expect(page.html.contains("<a href=\"README.md:3\">r</a>"))
    }

    @Test("Headings get GitHub anchors; a repeated one gets a number")
    func anchors() {
        let page = render("## What it does?\n\n## What it does?\n")
        #expect(page.html.contains("<h2 id=\"what-it-does\""))
        #expect(page.html.contains("<h2 id=\"what-it-does-1\""))
    }

    @Test("Fenced code is coloured by the fence tag; an unknown tag stays plain")
    func fencedCode() {
        let page = render("```swift\nlet x = \"a\"\n```\n\n```nope\nlet y\n```\n")
        #expect(
            page.html.contains(
                "<span class=\"sx-keyword\">let</span> x = <span class=\"sx-string\">&quot;a&quot;</span>"
            )
        )
        #expect(page.html.contains("<code>let y</code>"))
    }

    @Test("Fenced code is parsed by its grammar: a template substitution and JSX inside are code")
    func fencedCodeNested() {
        let page = render("```jsx\nconst el = <b id=\"a\">{`n ${1}`}</b>\n```\n")
        #expect(
            page.html.contains(
                "<span class=\"sx-markup-tag\">b</span> <span class=\"sx-markup-attr\">id</span>="
                    + "<span class=\"sx-string\">&quot;a&quot;</span>&gt;{<span class=\"sx-string\">`n </span>${"
                    + "<span class=\"sx-number\">1</span>}<span class=\"sx-string\">`</span>}"
            )
        )
    }

    @Test("Task items show read-only boxes; the first paragraph stays on the marker's line")
    func tasks() {
        let page = render("- [x] done\n- [ ] todo\n")
        #expect(page.html.contains("<li class=\"md-task\" data-line=\"1\"><span class=\"md-box md-box-on\""))
        #expect(page.html.contains("aria-checked=\"false\""))
        #expect(page.html.contains(">✓</span>done"))
        #expect(!page.html.contains("<p"))
    }

    @Test("A table sits in its own scrolling box, rows mapped, alignment kept")
    func table() {
        let page = render("| a | b |\n|:-|-:|\n| 1 | 2 |\n")
        #expect(page.html.contains("<div class=\"md-table\" data-line=\"1\"><table>"))
        #expect(page.html.contains("<th style=\"text-align: left\">a</th>"))
        #expect(page.html.contains("<tr data-line=\"3\"><td style=\"text-align: left\">1</td>"))
    }

    @Test("Images of the copy load from the copy's root, https ones from the network; others show a frame")
    func images() {
        let page = render(
            "![Logo](../assets/my%20logo.png) ![Net](https://x.io/a.png) ![Old](http://x.io/b.png) ![Up](../../a.png)",
            path: "docs/guide.md"
        )
        #expect(
            page.html.contains("<img src=\"/assets/my%20logo.png\" alt=\"Logo\" data-md-path=\"assets/my logo.png\">")
        )
        #expect(page.html.contains("<img src=\"https://x.io/a.png\" alt=\"Net\" data-md-external>"))
        #expect(page.html.contains("http://x.io/b.png · not loaded"))
        #expect(page.html.contains("../../a.png · not found"))
        #expect(page.html.contains("class=\"md-missing\""))
    }

    @Test("Link tooltips say where a link goes, and when its file is missing")
    func links() {
        let page = render(
            "[d](docs/decisions.md) [m](docs/missing.md) [w](https://github.com) [a](#install)",
            files: ["README.md", "docs/decisions.md"]
        )
        #expect(
            page.html.contains("<a href=\"docs/decisions.md\" title=\"Opens docs/decisions.md in the editor\">d</a>")
        )
        #expect(page.html.contains("title=\"docs/missing.md · not found\""))
        #expect(page.html.contains("title=\"https://github.com · opens in your browser\""))
        #expect(page.html.contains("<a href=\"#install\">a</a>"))
    }

    @Test("A link to a folder of the copy is found at any depth; a part of a name is not a folder")
    func folderLinks() {
        let page = render(
            "[s](src) [d](src/deep) [p](sr) [x](src/dee)",
            files: ["README.md", "src/deep/x/y.swift", "src/z.swift"]
        )
        #expect(page.html.contains("title=\"Opens src in the editor\""))
        #expect(page.html.contains("title=\"Opens src/deep in the editor\""))
        #expect(page.html.contains("title=\"sr · not found\""))
        #expect(page.html.contains("title=\"src/dee · not found\""))
    }

    @Test("Links resolve against the file's folder and never above the copy")
    func linkTargets() throws {
        #expect(MarkdownLinkTarget.resolve("#a%20b", from: "docs/") == .anchor("a b"))
        #expect(MarkdownLinkTarget.resolve("../README.md#x", from: "docs/") == .file(path: "README.md", anchor: "x"))
        #expect(MarkdownLinkTarget.resolve("/docs/a.md", from: "deep/er/") == .file(path: "docs/a.md", anchor: nil))
        #expect(MarkdownLinkTarget.resolve("./my%20file.md?raw=1", from: "") == .file(path: "my file.md", anchor: nil))
        #expect(MarkdownLinkTarget.resolve("../../x.md", from: "docs/") == .blocked)
        #expect(MarkdownLinkTarget.resolve("javascript:alert(1)", from: "") == .blocked)
        #expect(MarkdownLinkTarget.resolve("file:///etc/passwd", from: "") == .blocked)
        let web = try #require(URL(string: "https://example.com/a"))
        #expect(MarkdownLinkTarget.resolve("https://example.com/a", from: "") == .external(web))
        #expect(MarkdownFile.isMarkdown("docs/A.MarkDown"))
        #expect(!MarkdownFile.isMarkdown("notes.txt"))
    }

    @Test("The stylesheet takes its colours and type from the design tokens")
    func stylesheet() {
        let css = MarkdownStylesheet.css
        #expect(css.contains("color: \(DesignTokens.Color.textBody.hexString)"))
        #expect(css.contains("font-size: 24px; line-height: 32px; font-weight: 600;"))
        #expect(css.contains(".sx-keyword { color: \(DesignTokens.Color.syntaxKeyword.hexString); }"))
        #expect(css.contains("rgba(255, 255, 255, 0.07)"))
        #expect(css.contains("body { font-family: system-ui, -apple-system, sans-serif;"))
    }

    @Test("The page draws no scroller of its own; a wide block's is a 6-point knob, white at 27 %, 2 points in")
    func scroller() {
        let css = MarkdownStylesheet.css
        #expect(
            css.contains("html::-webkit-scrollbar, body::-webkit-scrollbar { display: none; width: 0; height: 0; }")
        )
        #expect(css.contains("::-webkit-scrollbar { width: 10px;"))
        #expect(css.contains("border-radius: 6px; border: 2px solid transparent;"))
        #expect(css.contains("background-color: rgba(255, 255, 255, 0.27); }"))
    }

    @Test("A fenced block carries its exact source for the copy button, escaped")
    func copyButton() {
        let page = render("```swift\nlet a = \"<b>\" & 'x'\n    indented\n```")
        #expect(page.html.contains("<div class=\"md-code\">"))
        #expect(page.html.contains("class=\"md-copy\""))
        #expect(
            page.html.contains(
                "data-md-copy=\"let a = &quot;&lt;b&gt;&quot; &amp; &#39;x&#39;\n    indented\""
            )
        )
        #expect(page.html.contains("<svg"))
    }

    @Test("With listed files only, a relative link is a link only to a file of the list")
    func listedFilesOnly() {
        func render(_ text: String, path: String = "docs/guide.md", files: [String]?) -> String {
            MarkdownHTML.render(
                text,
                at: MarkdownLocation(path: path, files: files),
                options: .listedFilesOnly
            ).html
        }
        let files = ["docs/guide.md", "docs/a.md", "my pic.md"]
        #expect(
            render("[a](a.md)", files: files).contains("<a href=\"a.md\" title=\"Opens docs/a.md in the editor\">a</a>")
        )
        #expect(render("[a](a.md#part)", files: files).contains("<a href=\"a.md#part\""))
        #expect(render("[own](guide.md)", files: files).contains("<a href=\"guide.md\""))
        #expect(render("[pic](/my%20pic.md)", files: files).contains("<a href=\"/my%20pic.md\""))

        // Not among them, a folder of them, above the root: the text alone, its own marks kept.
        #expect(render("[**gone**](b.md)", files: files) == "<p data-line=\"1\"><strong>gone</strong></p>\n")
        #expect(!render("[docs](.)", files: files).contains("<a"))
        #expect(!render("[up](../../x.md)", files: files).contains("<a"))
        #expect(!render("[bad](javascript:alert(1))", files: files).contains("<a"))

        // No list: no relative link at all.
        #expect(!render("[a](a.md)", files: nil).contains("<a"))
        #expect(!render("[a](a.md)", files: []).contains("<a"))

        // Whatever the list, these stay links.
        #expect(render("[web](https://example.com)", files: nil).contains("<a href=\"https://example.com\""))
        #expect(render("[mail](mailto:a@example.com)", files: nil).contains("<a href=\"mailto:a@example.com\""))
        #expect(render("[part](#part)", files: nil).contains("<a href=\"#part\""))

        // Without the option nothing changes.
        #expect(
            MarkdownHTML.render("[a](b.md)", at: MarkdownLocation(path: "c.md", files: [])).html.contains(
                "<a href=\"b.md\""
            )
        )
    }

    @Test("A header left empty stays off the page, and the text under it keeps its line numbers")
    func blankedHeader() {
        let file = "---\nname: tips\ndescription: <b>hidden</b>\n---\n\n# Title\n\nText."
        let page = MarkdownHTML.render(Frontmatter.blankingHeader(in: file), at: MarkdownLocation(path: "a.md"))
        #expect(!page.html.contains("tips"))
        #expect(!page.html.contains("hidden"))
        #expect(page.html.contains("<h1 id=\"title\" data-line=\"6\">Title</h1>"))
        #expect(page.html.contains("<p data-line=\"8\">Text.</p>"))
        #expect(page.lineCount == 8)

        #expect(Frontmatter.blankingHeader(in: "# No header\n---\n") == "# No header\n---\n")
        #expect(Frontmatter.blankingHeader(in: "---\nnever closed") == "---\nnever closed")
        #expect(Frontmatter.blankingHeader(in: "---\r\na: 1\r\n---\r\nText") == "\n\n\nText")
    }
}
