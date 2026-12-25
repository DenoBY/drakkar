import Testing

@testable import DrakkarModel

@Suite("Claude files that run something")
struct ClaudeRunningMarkdownTests {
    @Test("A header that runs or allows something, or that Drakkar does not know, makes a file run")
    func runningHeaders() {
        let cases: [(String, [String])] = [
            ("name: a\ndescription: b\nmodel: opus", []),
            ("author: me\ntags: [a, b]", []),
            ("name: a\ntools:\n- Read", []),
            ("allowed-tools: Bash", ["allowed-tools: Bash"]),
            ("allowed-tools:\n- Bash(git:*)", ["allowed-tools: Bash(git:*)"]),
            ("allowed-tools:", ["allowed-tools in its header"]),
            ("name: a\nhooks:\n  Stop:\n    - x", ["hooks in its header"]),
            ("mcpServers: [db]\npermissionMode: x", ["mcpServers in its header", "permissionMode in its header"]),
            ("something-new: yes\nallowed-tools: Bash", ["allowed-tools: Bash", "unknown header key something-new"]),
        ]
        for (header, runs) in cases {
            #expect(ClaudeRunningMarkdown.runs(in: "---\n\(header)\n---\nText.") == runs, "\(header.debugDescription)")
        }
    }

    @Test("A header this reader does not understand counts as running something")
    func unreadableHeaders() {
        let odd = [
            "---\n? hooks\n: x\n---\nx",
            "---\n  hooks: x\nname: a\n---\nx",
            "---\nname: a\rhooks: x\n---\nx",
            "---\nname: a\u{2028}hooks: x\n---\nx",
            "---\n\"hooks\": x\n---\nx",
            "---\nname:hooks\n---\nx",
            "---\n- a\n---\nx",
            "---\nname: a\njust words\n---\nx",
            "---\nallowed-tools: Bash\n--- x\nx",
            "---\nallowed-tools: Bash ---\nx",
            "---\nallowed-tools: Bash ---\nname: a\n---\nx",
            "---\ndescription: a --- b\nname: a\n---\nx",
            "\u{FEFF}---\nallowed-tools: Bash\n---\nx",
            "---\u{0C}\nallowed-tools: Bash\n---\nx",
            "---\rallowed-tools: Bash\r---\rx",
            "\n---\nallowed-tools: Bash\n---\nx",
        ]
        for text in odd {
            #expect(
                ClaudeRunningMarkdown.runs(in: text).contains("a header Drakkar cannot read"),
                "\(text.debugDescription)"
            )
        }
        #expect(ClaudeRunningMarkdown.runs(in: "Text.\n\n---\n\nMore --- text.").isEmpty)
        #expect(ClaudeRunningMarkdown.runs(in: "---\n# a comment\nname: a\n\ndescription: |\n  b\n  c\n---\nx").isEmpty)
    }

    @Test("Commands run as the file loads come after what its header runs, whatever part of the file holds them")
    func commands() {
        #expect(ClaudeRunningMarkdown.runs(in: "Run !`date`") == ["!`date`"])
        #expect(ClaudeRunningMarkdown.runs(in: "---\nname: a\ndescription: !`date`\n---\nx") == ["!`date`"])
        let both = "---\nhooks: x\n---\n```!\nls\n```\n"
        #expect(ClaudeRunningMarkdown.runs(in: both) == ["hooks in its header", "```!\nls\n```"])
    }
}
