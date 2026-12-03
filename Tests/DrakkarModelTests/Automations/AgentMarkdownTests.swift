import DrakkarModel
import Foundation
import Testing

@Suite("Markdown an agent escaped twice")
struct AgentMarkdownTests {
    @Test("Escaped line breaks and tabs become real ones, and the bold and the list around them stay")
    func escapedBreaks() {
        let sent = #"**No data.**\n\nPeriod: 02.12\n\n**Open**\n- P1 Orders\n- P2 Logins\n\tindented"#
        let read = "**No data.**\n\nPeriod: 02.12\n\n**Open**\n- P1 Orders\n- P2 Logins\n\tindented"
        #expect(AgentMarkdown.withLineBreaks(sent) == read)
    }

    @Test(
        "Text with a real line break is taken as written, escapes and all",
        arguments: [
            "Split it:\n\n```swift\nlet lines = text.split(separator: \"\\n\")\n```",
            #"A line"# + "\n" + #"and `printf 'a\n'`, and C:\new"#,
            "Two\r\nlines with \\n",
        ]
    )
    func realBreaks(text: String) {
        #expect(AgentMarkdown.withLineBreaks(text) == text)
    }

    @Test(
        "One line with no escape outside a code span is taken as written",
        arguments: [
            #"Split on `\n` before parsing"#,
            #"Call ``split("\n")`` once"#,
            #"A tab: `\t`, nothing else"#,
            #"Only a \t here"#,
            #"An escaped \\n stays"#,
            "No escapes at all",
            "",
        ]
    )
    func oneLine(text: String) {
        #expect(AgentMarkdown.withLineBreaks(text) == text)
    }

    @Test("A code span keeps its escapes while the text around it gets its line breaks")
    func codeSpanInEscapedText() {
        let sent = #"Split on `"\n"`:\n\n- `a\nb` stays\n- \\n stays escaped"#
        #expect(AgentMarkdown.withLineBreaks(sent) == "Split on `\"\\n\"`:\n\n- `a\\nb` stays\n- \\\\n stays escaped")
    }

    @Test("A fence is no code span: the block inside it gets its line breaks, and an unclosed backtick none of its own")
    func fenceAndLoneBacktick() {
        let sent = #"Run:\n\n```sh\nmake `name`\n```\n\nA lone ` here\nthen"#
        #expect(AgentMarkdown.withLineBreaks(sent) == "Run:\n\n```sh\nmake `name`\n```\n\nA lone ` here\nthen")
    }

    @Test("An Inbox item saved with escaped line breaks reads with real ones, in its body and its points")
    func storedItemReads() throws {
        let json = #"""
            {"id": "\#(UUID().uuidString)", "automation_id": "\#(UUID().uuidString)", "automation_name": "Logs",
             "created_at": "2026-12-03T08:17:30Z", "title": "Prod", "kind": "report",
             "body": "**Bold.**\\n\\nPeriod\\n- P1",
             "plan": [{"title": "P9", "detail": "## Cause\\nREST", "summary": "Fails, `a\\nb`", "solution": "Fix"}]}
            """#
        let item = try InboxItem.parse(Data(json.utf8))
        #expect(item.body == "**Bold.**\n\nPeriod\n- P1")
        let point = try #require(item.planPoints.first)
        #expect(point.detail == "## Cause\nREST")
        #expect(point.summary == #"Fails, `a\nb`"#)
        #expect(point.solution == "Fix")
    }
}
