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
