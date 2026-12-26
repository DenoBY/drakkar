import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@Test("Claude and Codex are offered, Claude the default one; a shell is no agent and has no install guide")
func agentKinds() {
    #expect(AgentKind.offered == [.claude, .codex])
    #expect(AgentKind.defaultAgent == .claude)
    #expect(AgentKind.impliedAgent == .claude)
    #expect(AgentKind.claude.isAgent)
    #expect(!AgentKind.shell.isAgent)
    #expect(AgentKind.claude.installGuide?.host() == "docs.claude.com")
    #expect(AgentKind.shell.installGuide == nil)
}

@Test("Saved kinds keep their names: claude and shell")
func agentKindNames() throws {
    #expect(AgentKind.claude.name == "claude")
    #expect(AgentKind.shell.name == "shell")
    let decoded = try JSONDecoder().decode([AgentKind].self, from: Data(#"["claude","shell"]"#.utf8))
    #expect(decoded == [.claude, .shell])
}

@Test("A kind's words come from its agent's definition; a shell keeps its own mark and has no sign-in")
func agentKindWords() {
    let claude = ClaudeAgent()
    #expect(AgentKind.claude.displayName == claude.displayName)
    #expect(AgentKind.claude.productName == claude.productName)
    #expect(AgentKind.claude.mark == claude.mark)
    #expect(AgentKind.claude.signInCommand == claude.signInCommand)
    #expect(AgentKind.shell.mark == "❯")
    #expect(AgentKind.shell.productName == "shell")
    #expect(AgentKind.shell.signInCommand == nil)
}

@Test("A variable an agent's program keeps names that agent; any other reaches Scratch")
func variableOwner() {
    #expect(ConnectionEnv.owner(of: "CLAUDE_CONFIG_DIR") == .claude)
    #expect(ConnectionEnv.owner(of: "ZABBIX_TOKEN") == nil)
}

#if DEBUG
    @Test("The tests' own agent is known and never offered to a user")
    func fakeAgentIsNotOffered() {
        #expect(AgentKind.agents == [.claude, .codex, .fake])
        #expect(AgentKind.fake.isAgent)
        #expect(!AgentKind.offered.contains(.fake))
    }

    @Test("The agent that asks for copies of its subagents makes them, whatever agents run beside it")
    func copyMakerAsksForCopies() {
        let fake = FakeAgent().profile
        #expect(AgentRegistry([fake, ClaudeAgent.profile]).copyMaker == ClaudeAgent.worktrees)
        #expect(AgentRegistry([fake]).copyMaker == nil)
    }

    @Test("An agent Drakkar runs is recognized by its own convention alone")
    func runAgentIsRecognizedOnce() {
        var run = FakeAgent().profile
        run.worktrees.id = "cursor"
        let conventions = AgentRegistry([ClaudeAgent.profile, run]).worktreeConventions
        #expect(conventions.filter { $0.id == "cursor" } == [run.worktrees])
        #expect(Set(conventions.map(\.id)).count == conventions.count)
        #expect(conventions.contains { $0.id == "gemini" })
    }
#endif

@Test("Synced files are recorded for the agent whose root they name first, else for the first agent")
func syncedFilesOwner() {
    let registry = AgentDefinitions.known.registry
    #expect(registry.fileSet(syncing: [".env", ".claude/skills"])?.agent == "claude")
    #expect(registry.fileSet(syncing: [".env"])?.agent == "claude")
    #expect(AgentRegistry([]).fileSet(syncing: [".claude"]) == nil)
}

@Test("Synced files keep to what each agent never carries, whichever agent their record names")
func syncedFilesRules() throws {
    let registry = AgentDefinitions.known.registry
    let set = try #require(registry.fileSet(syncing: [".env"]))
    #expect(set.neverCarried == registry.fileSets.flatMap(\.neverCarried))
    #expect(!set.with(roots: [".claude"]).carries(".claude/worktrees/a/file"))
    #expect(set.with(roots: [".claude"]).carries(".claude/skills/build/SKILL.md"))
    #expect(!set.with(roots: [".codex"]).carries(".codex/auth.json"))
    #expect(!set.with(roots: [".codex"]).carries(".codex/sessions/2026/a.jsonl"))
    #expect(set.with(roots: [".codex"]).carries(".codex/config.toml"))
}

#if DEBUG
    @Test("The answer of workspace_settings names everyone who reads a preset")
    func sharedPresetInWords() {
        let list = WorkspaceCopyList(copied: [], synced: [], presets: AgentDefinitions.known.registry.presets)
        let told = WorkspaceSettingsWords.presets(of: list).first { $0["path"] == "AGENTS.md" }
        #expect(told?["agent"] == "claude, codex")
    }

    @Test("A file several agents read is one preset, theirs together")
    func sharedPreset() throws {
        var other = FakeAgent().profile
        other.files.roots = ["AGENTS.md", "FAKE.md"]
        let registry = AgentRegistry([ClaudeAgent.profile, other])
        #expect(registry.presets.map(\.path) == ClaudeAgent.files.roots + ["FAKE.md"])
        let shared = try #require(registry.preset(named: "/AGENTS.md"))
        #expect(shared.agents == [ClaudeAgent.files.agent, other.files.agent])
        #expect(registry.presetExamples == ".claude/, CLAUDE.md and AGENTS.md")
    }
#endif
