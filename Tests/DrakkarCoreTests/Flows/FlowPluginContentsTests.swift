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
