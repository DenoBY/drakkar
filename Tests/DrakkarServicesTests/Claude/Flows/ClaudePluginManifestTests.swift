import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Claude plugin files")
struct ClaudePluginManifestTests {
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
        #expect(FlowPluginContents(name: "x", skills: 1).detail(agent: .claude) == "1 skill")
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

    @Test("A ~/.claude agent with every tool can edit; an unknown model stays the same as main")
    func agentMapping() {
        let item = ClaudeHomeItems.agent(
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
