import Foundation
import Testing

@testable import DrakkarCore

@Suite("Flow plugin contents")
struct FlowPluginContentsTests {
    @Test("A git source: URLs as they are, owner/repo on GitHub, nothing that reads as an option")
    func gitURL() {
        #expect(FlowPluginSource.gitURL(from: "acme/conventions") == "https://github.com/acme/conventions.git")
        #expect(FlowPluginSource.gitURL(from: " https://x.org/a.git ") == "https://x.org/a.git")
        #expect(FlowPluginSource.gitURL(from: "git@github.com:acme/a.git") == "git@github.com:acme/a.git")
        #expect(FlowPluginSource.gitURL(from: "--upload-pack=x/y") == nil)
        #expect(FlowPluginSource.gitURL(from: "ext::sh -c x") == nil)
        #expect(FlowPluginSource.gitURL(from: "a/b/c") == nil)
        #expect(
            FlowPluginSource.git("https://github.com/acme/a.git").text(home: "/Users/me") == "git · github.com/acme/a"
        )
        #expect(FlowPluginSource.folder("/Users/me/p").text(home: "/Users/me") == "folder · ~/p")
        #expect(FlowPluginSource.shown("/Users/me/a/b@1/", home: "/Users/me") == "~/a/b@1")
        #expect(FlowPluginSource.shown("/Users/meme/a/", home: "/Users/me") == "/Users/meme/a")
        #expect(FlowPluginSource.shown("/", home: "/Users/me") == "/")
    }

    @Test("A header that runs or allows something, or that Drakkar does not know, makes a file run")
    func runningHeaders() {
        #expect(FlowPluginContents.runs(markdown: "---\nname: a\ndescription: b\nmodel: opus\n---\nText.") == nil)
        #expect(FlowPluginContents.runs(markdown: "---\nallowed-tools: Bash\n---\nx") == "allowed-tools: Bash")
        #expect(
            FlowPluginContents.runs(markdown: "---\nname: a\nhooks:\n  Stop:\n    - x\n---\nx")
                == "hooks in its header"
        )
        #expect(FlowPluginContents.runs(markdown: "---\nmcpServers: [db]\n---\nx") == "mcpServers in its header")
        #expect(
            FlowPluginContents.runs(markdown: "---\nsomething-new: yes\n---\nx") == "unknown header key something-new"
        )
        #expect(FlowPluginContents.runs(markdown: "---\nauthor: me\ntags: [a, b]\n---\nx") == nil)
        #expect(
            FlowPluginContents.runs(markdown: "---\nallowed-tools:\n- Bash(git:*)\n---\nx")
                == "allowed-tools: Bash(git:*)"
        )
        #expect(FlowPluginContents.runs(markdown: "---\nname: a\ntools:\n- Read\n---\nx") == nil)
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
                FlowPluginContents.runs(markdown: text) == "a header Drakkar cannot read",
                "\(text.debugDescription)"
            )
        }
        #expect(
            FlowPluginContents.runs(markdown: "---\n# a comment\nname: a\n\ndescription: |\n  b\n  c\n---\nx") == nil
        )
        #expect(FlowPluginContents.runs(markdown: "Run !`date`") == "runs !`date`")
    }

    @Test("A skill or agent is named by its header, else by its file; a missing description is empty")
    func items() {
        #expect(
            FlowPluginItem(markdown: "---\nname: style\ndescription: >\n  Keeps\n  style\n---\nTabs.", fallback: "x")
                == FlowPluginItem(name: "style", description: "Keeps style")
        )
        #expect(FlowPluginItem(markdown: "Tabs.", fallback: "style") == FlowPluginItem(name: "style"))
        let counted = FlowPluginContents(name: "x", skills: 2, agents: 1)
        #expect(counted.skills.map(\.name) == ["skill-1", "skill-2"])
        #expect(counted.detail(agent: .claude) == "2 skills, 1 agent")
    }
}
