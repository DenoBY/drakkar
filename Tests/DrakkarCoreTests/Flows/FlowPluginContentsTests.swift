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

    @Test("Hooks and servers are read from their files and from plugin.json, bare or wrapped")
    func parts() {
        let manifest = Data(
            #"{"name": "x", "hooks": {"Stop": [{"hooks": [{"type": "http", "url": "https://h"}]}]}, "mcpServers": "./m.json"}"#
                .utf8
        )
        guard case .inline(let hooks) = FlowPluginContents.reference("hooks", inManifest: manifest) else {
            Issue.record("No inline hooks")
            return
        }
        #expect(
            FlowPluginContents.hooks(from: hooks) == [
                FlowPluginHook(event: "Stop", matcher: "", handler: "http https://h")
            ]
        )
        #expect(FlowPluginContents.reference("mcpServers", inManifest: manifest) == .files(["./m.json"]))
        let servers = FlowPluginContents.servers(
            from: Data(#"{"db": {"command": "db", "args": ["--ro"]}}"#.utf8),
            kind: .mcp
        )
        #expect(servers == [FlowPluginServer(kind: .mcp, name: "db", launch: "db --ro")])
        #expect(FlowPluginContents(name: "x", skills: 1).detail == "1 skill")
        #expect(throws: FlowPluginError.badManifest("plugin.json has no name")) {
            try FlowPluginContents.name(fromManifest: Data("{}".utf8))
        }
        #expect(throws: FlowPluginError.badManifest("plugin.json is not a JSON object")) {
            try FlowPluginContents.name(fromManifest: Data("[1]".utf8))
        }
    }

    @Test("plugin.json that is not JSON says where it breaks")
    func manifestSyntax() {
        #expect {
            try FlowPluginContents.name(fromManifest: Data("{\n  \"name\": \"x\",,\n}".utf8))
        } throws: { error in
            guard case .badManifest(let reason) = error as? FlowPluginError else { return false }
            return reason.hasPrefix("plugin.json: ") && reason.contains("line 2") && !reason.hasSuffix(".")
        }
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

    @Test("plugin.json paths of commands, agents and skills: inside the plugin, else unread")
    func componentPaths() {
        func paths(_ json: String) -> [String]? {
            FlowPluginContents.componentPaths("commands", inManifest: Data(json.utf8))
        }
        #expect(paths(#"{"name": "x"}"#) == [])
        #expect(paths(#"{"commands": "./extra/"}"#) == ["extra"])
        #expect(paths(#"{"commands": ["./a.md", "b/", "."]}"#) == ["a.md", "b", ""])
        #expect(paths(#"{"commands": "../x"}"#) == nil)
        #expect(paths(#"{"commands": "/tmp/x"}"#) == nil)
        #expect(paths(#"{"commands": {"a": {"source": "./a.md"}}}"#) == nil)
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
        #expect(counted.detail == "2 skills, 1 agent")
    }

    @Test("A ~/.claude agent with every tool can edit; an unknown model stays the same as main")
    func agentMapping() {
        let item = ClaudeHomeItem.agent(
            file: "fixer.md",
            text:
                "---\nname: fixer\ndescription: |\n  Fixes things\n  quickly\nmodel: gpt\ntools:\n  - Read\n  - Bash\n---\nFix."
        )
        guard case .role(let role) = item.line.kind else {
            Issue.record("Not a role")
            return
        }
        #expect(role.callItFor == "Fixes things quickly")
        #expect(role.model == .sameAsMain)
        #expect(role.access == .canEdit)
        #expect(role.instructions == "Fix.")
        #expect(item.dropped == ["model: gpt", "tools: Read, Bash"])
    }
}
