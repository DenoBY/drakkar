import DrakkarModel
import Foundation
import Testing

struct SessionNamingTests {
    private static func prompt(_ line: String, title: String? = nil) -> AgentEvent {
        AgentEvent(agent: .claude, sessionID: "s", kind: .promptSubmitted(by: .user, title: title, line: line))
    }

    @Test func aTitleComesBeforeTheFirstPromptAndARenameBeforeATitle() {
        var naming = SessionNaming()
        naming.take(Self.prompt("Fix login"))
        naming.take(Self.prompt("And tests"))
        #expect(naming.shown == "Fix login" && !naming.hasTitle)
        naming.take(SessionTitle(text: "Login", source: .generated))
        #expect(naming.shown == "Login" && naming.hasTitle)
        naming.take(Self.prompt("More", title: "login form"))
        #expect(naming.shown == "login form")
        naming.take(SessionTitle(text: "Forms", source: .custom))
        #expect(naming.shown == "Forms")
    }

    @Test func aPromptHeardInTheMiddleGivesWayToTheFirstOneRead() {
        var naming = SessionNaming(missedStart: true)
        naming.take(Self.prompt("And tests"))
        naming.take(Self.prompt("Once more"))
        #expect(naming.shown == "And tests")
        naming.take(SessionTitle(text: "Fix login", source: .firstPrompt))
        #expect(naming.shown == "Fix login")
    }
}
