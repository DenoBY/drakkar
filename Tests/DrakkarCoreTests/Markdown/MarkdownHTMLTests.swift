import DrakkarCore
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

    @Test("With file-line links, inline code that names a file is a link to it at its line")
    func fileLineLinks() {
        let text =
            "Watch `Sources/Git/RefWatcher.swift:42` and `README.md:3`, read `docs/setup.md`; `value.count` stays."
        let page = MarkdownHTML.render(text, at: MarkdownLocation(path: ""), options: .fileLines)
        #expect(
            page.html.contains(
                "<a class=\"md-path\" href=\"Sources/Git/RefWatcher.swift:42\" "
                    + "title=\"Opens Sources/Git/RefWatcher.swift at line 42 in Files\">"
                    + "<code>Sources/Git/RefWatcher.swift:42</code></a>"
            )
        )
        #expect(page.html.contains("title=\"Opens README.md at line 3 in Files\"><code>README.md:3</code></a>"))
        #expect(page.html.contains("title=\"Opens docs/setup.md in Files\"><code>docs/setup.md</code></a>"))
        #expect(page.html.contains(" <code>value.count</code> "))
        #expect(MarkdownStylesheet.css.contains(".md-path code { color: inherit; }"))
    }

    @Test("Without file-line links, a path with a line is plain inline code, as in Files")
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

    @Test("Images of the copy load from the copy's root; others show the not-found frame")
    func images() {
        let page = render(
            "![Logo](../assets/my%20logo.png) ![Net](https://x.io/a.png) ![Up](../../a.png)",
            path: "docs/guide.md"
        )
        #expect(
            page.html.contains("<img src=\"/assets/my%20logo.png\" alt=\"Logo\" data-md-path=\"assets/my logo.png\">")
        )
        #expect(page.html.contains("https://x.io/a.png · not loaded"))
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
}
