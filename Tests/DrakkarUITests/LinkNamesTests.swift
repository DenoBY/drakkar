import DrakkarCore
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Linked workspace notes")
struct LinkNamesTests {
    @Test("The other half's note names the primary's claude or shell and its repository")
    func secondaryNote() {
        func note(_ agent: AgentKind?, _ text: String) -> String {
            LinkNames.secondaryNote(WorkspaceNote(agent: agent, text: text), primary: "backend")
        }
        #expect(note(.claude, "working") == "claude in backend · working")
        #expect(note(.claude, "working · merged") == "claude in backend · working · merged")
        #expect(note(.claude, "stopped") == "claude in backend · stopped")
        #expect(note(nil, "shell") == "shell in backend")
        #expect(note(nil, "shell · merged") == "shell in backend · merged")
        #expect(note(nil, "needs you · 2 tabs") == "backend · needs you · 2 tabs")
        #expect(note(nil, "No tab open · click to open") == "backend · No tab open · click to open")
    }
}
