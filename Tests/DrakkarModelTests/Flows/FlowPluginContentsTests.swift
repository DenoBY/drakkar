import Foundation
import Testing

@testable import DrakkarModel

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

    @Test("A skill's file named SKILL.md in another case does not go into the plugin over the skill's own")
    func skillFileInAnotherCase() {
        let files = ["skill.md", "Skill.MD", "notes/skill.md"].map {
            FlowSkillFile(path: $0, data: Data("source".utf8), digest: "aa")
        }
        let skill = FlowSkill(name: "notes", when: "w", body: "Read.", files: files)
        let line = FlowLine(id: "notes", title: "N", kind: .skill(skill))
        let flow = Flow(slug: "default", name: "Default", lines: [line])
        #expect(Array(ClaudeFlowPlugin.skillFiles(of: flow).keys) == ["skills/notes/notes/skill.md"])
    }

    @Test("Contents counted by number are named skill-1, agent-1; the note counts them")
    func counted() {
        let counted = FlowPluginContents(name: "x", skills: 2, agents: 1)
        #expect(counted.skills.map(\.name) == ["skill-1", "skill-2"])
        #expect(counted.detail(agent: .claude) == "2 skills, 1 agent")
    }

    @Test("What runs lists hooks, programs, servers, then running files; any of them asks Allow")
    func runs() {
        let contents = FlowPluginContents(
            name: "x",
            hooks: [FlowPluginHook(event: "Stop", matcher: "", handler: "./stop.sh")],
            programs: ["bin/tool"],
            servers: [FlowPluginServer(kind: .mcp, name: "docs", launch: "npx docs")],
            runningFiles: ["skills/a/SKILL.md: runs x", "bin/more: " + FlowPluginContents.linkOutNote]
        )
        #expect(
            contents.runsText
                == "Hook Stop: ./stop.sh\nbin/tool\nMCP server docs: npx docs\nskills/a/SKILL.md: runs x\nbin/more: "
                + FlowPluginContents.linkOutNote
        )
        #expect(contents.detail(agent: .claude) == "hooks, MCP, bin, runs commands")
        #expect(contents.withoutLinkNotes.runningFiles == ["skills/a/SKILL.md: runs x"])
        #expect(contents.needsAllow)
        #expect(FlowPluginContents(name: "x", programs: ["bin/tool"]).needsAllow)
        #expect(!FlowPluginContents(name: "x", skills: 3).needsAllow)
    }
}
