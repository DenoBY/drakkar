import DrakkarModel
import Foundation
import Testing

@Test("Claude is the only agent and the default one; a shell is no agent and has no install guide")
func agentKinds() {
    #expect(AgentKind.agents == [.claude])
    #expect(AgentKind.defaultAgent == .claude)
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
}
