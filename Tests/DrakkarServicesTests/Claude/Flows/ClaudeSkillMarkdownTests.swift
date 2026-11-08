import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Claude skill files")
struct ClaudeSkillMarkdownTests {
    @Test("A header that runs or allows something, or that Drakkar does not know, makes a file run")
    func runningHeaders() {
        #expect(ClaudeSkillMarkdown.runs(markdown: "---\nname: a\ndescription: b\nmodel: opus\n---\nText.") == nil)
        #expect(ClaudeSkillMarkdown.runs(markdown: "---\nallowed-tools: Bash\n---\nx") == "allowed-tools: Bash")
        #expect(
            ClaudeSkillMarkdown.runs(markdown: "---\nname: a\nhooks:\n  Stop:\n    - x\n---\nx")
                == "hooks in its header"
        )
        #expect(ClaudeSkillMarkdown.runs(markdown: "---\nmcpServers: [db]\n---\nx") == "mcpServers in its header")
        #expect(
            ClaudeSkillMarkdown.runs(markdown: "---\nsomething-new: yes\n---\nx") == "unknown header key something-new"
        )
        #expect(ClaudeSkillMarkdown.runs(markdown: "---\nauthor: me\ntags: [a, b]\n---\nx") == nil)
        #expect(
            ClaudeSkillMarkdown.runs(markdown: "---\nallowed-tools:\n- Bash(git:*)\n---\nx")
                == "allowed-tools: Bash(git:*)"
        )
        #expect(ClaudeSkillMarkdown.runs(markdown: "---\nname: a\ntools:\n- Read\n---\nx") == nil)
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
        ]
        for text in odd {
            #expect(
                ClaudeSkillMarkdown.runs(markdown: text) == "a header Drakkar cannot read",
                "\(text.debugDescription)"
            )
        }
        #expect(
            ClaudeSkillMarkdown.runs(markdown: "---\n# a comment\nname: a\n\ndescription: |\n  b\n  c\n---\nx") == nil
        )
        #expect(ClaudeSkillMarkdown.runs(markdown: "Run !`date`") == "runs !`date`")
    }

    @Test("A skill or agent is named by its header, else by its file; a missing description is empty")
    func items() {
        #expect(
            ClaudeSkillMarkdown.item(
                markdown: "---\nname: style\ndescription: >\n  Keeps\n  style\n---\nTabs.",
                fallback: "x"
            ) == FlowPluginItem(name: "style", description: "Keeps style")
        )
        #expect(ClaudeSkillMarkdown.item(markdown: "Tabs.", fallback: "style") == FlowPluginItem(name: "style"))
    }
}
