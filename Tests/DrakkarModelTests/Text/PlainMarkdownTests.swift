import DrakkarModel
import Testing

@Suite("Markdown as the plain text of a notification")
struct PlainMarkdownTests {
    @Test(
        "The words stay, the marks and addresses go",
        arguments: [
            ("All good.", "All good."),
            (
                "**Финал готов**, открыл его в браузере: [черновик](https://claude.ai/artifact/Uo2Z). Первым стоит **код**",
                "Финал готов, открыл его в браузере: черновик. Первым стоит код"
            ),
            ("*a* _b_ __c__ ***d*** ~~e~~", "a b c d e"),
            ("**bold with _nested `code`_ and [a **link**](https://a.b/c)**", "bold with nested code and a link"),
            ("Run `npm test` and ``a ` b``", "Run npm test and a ` b"),
            ("`__init__` and `**kwargs`, not \\*this\\*", "__init__ and **kwargs, not *this*"),
            ("snake_case_name, 2 * 3 * 4, 2**8, ~5 min, ~/Projects, *.swift", nil),
            ("rows[i][j], tasks[0], [x]", nil),
            ("🎉 **Готово**🎉 👩‍👩‍👧 **«Да»**", "🎉 Готово🎉 👩‍👩‍👧 «Да»"),
            ("**wrapped\nover lines** end", "wrapped\nover lines end"),
            ("![Chart](a.png) ![](b.png)and [![Logo](c.png)](https://a.b)", "Chart and Logo"),
            ("one\\\ntwo", "one\ntwo"),
        ] as [(String, String?)]
    )
    func inline(markdown: String, text: String?) {
        #expect(PlainMarkdown.text(markdown) == text ?? markdown)
    }

    @Test(
        "An address without words is its host",
        arguments: [
            ("https://claude.ai/artifact/Uo2Z", "claude.ai"),
            ("[](https://claude.ai/artifact/Uo2Z)", "claude.ai"),
            ("[https://claude.ai/a](https://claude.ai/a)", "claude.ai"),
            ("<https://www.example.com/a?b=c>", "example.com"),
            ("Runs at http://localhost:3000/cart.", "Runs at localhost:3000."),
            ("(https://user:secret@example.com/a), **https://a.b/c**", "(example.com), a.b"),
            ("[docs][1] say so\n\n[1]: https://a.b/c", "docs say so"),
            ("https:// is a scheme", "https:// is a scheme"),
        ]
    )
    func addresses(markdown: String, text: String) {
        #expect(PlainMarkdown.text(markdown) == text)
    }

    @Test("Headings, quotes and lists are their words, a number stays, and empty lines are one")
    func blocks() {
        let markdown = """
            ## Итоги ##



            > Checked:
            - **cart** passes
            * [x] totals
              + nested
            1. First
            2) Second

            ---
            Done
            #tag
            """
        let text = "Итоги\n\nChecked:\ncart passes\ntotals\nnested\n1. First\n2) Second\n\nDone\n#tag"
        #expect(PlainMarkdown.text(markdown) == text)
    }

    @Test("Code blocks and tables are left out, unless there is nothing else")
    func leftOut() {
        let table = "| Case | Text |\n|---|:-:|\n| **Done** | `ok` |"
        let code = "```swift\nlet a = \"**\"\n```"
        #expect(PlainMarkdown.text("Before\n\(code)\nafter:\n\n\(table)\n\nEnd") == "Before\nafter:\n\nEnd")
        #expect(PlainMarkdown.text(code) == "let a = \"**\"")
        #expect(PlainMarkdown.text(table) == "Case · Text\nDone · ok")
        #expect(PlainMarkdown.text("a | b\n--|--\n1 | 2\nc") == "c")
        #expect(PlainMarkdown.text("~~~\na\n```\nb\n~~~\nc") == "c")
        #expect(PlainMarkdown.text("ls | wc -l") == "ls | wc -l")
    }

    @Test(
        "What was cut in the middle of a mark reads without it",
        arguments: [
            ("**Финал гото…", "Финал гото…"),
            ("See [черновик](https://claude.ai/arti…", "See черновик"),
            ("Run `npm te…", "Run npm te…"),
            ("Look:\n```\nnpm test", "Look:"),
            ("**a** and **b", "a and b"),
        ]
    )
    func cut(markdown: String, text: String) {
        #expect(PlainMarkdown.text(markdown) == text)
    }

    @Test("Nothing to show is empty", arguments: ["", " \n\n ", "---", "![](a.png)", "```\n```"])
    func empty(markdown: String) {
        #expect(PlainMarkdown.text(markdown).isEmpty)
    }

    @Test(
        "A text of any length and shape is read to its limit",
        arguments: [
            "слово ", "[", "[a](", "**a ", "`", "``` ", "[[a](b)", "*_", "![", "a\u{301}", "|", "> ", "https://a ",
        ]
    )
    func long(piece: String) {
        let text = PlainMarkdown.text(String(repeating: piece, count: 100_000))
        #expect(text.unicodeScalars.count <= 16_000)
    }
}
