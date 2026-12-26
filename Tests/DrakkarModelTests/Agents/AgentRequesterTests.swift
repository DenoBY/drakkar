import DrakkarModel
import Testing

@Suite("Who answers for a request: the conversation that made it, its stand-in, or nobody")
struct AgentRequesterTests {
    private let made = AgentRequester(pane: "tab-1", session: "asked")

    private func move(
        _ requester: AgentRequester,
        in pane: String,
        from old: String,
        to session: String,
        besides others: [OpenAgent] = []
    ) -> AgentRequester {
        let open = others + [OpenAgent(pane: pane, session: session)]
        return requester.following(pane: pane, from: old, to: session, among: open)
    }

    @Test("The conversation that asked goes on after an accidental /clear in another tab, whose first tab closes")
    func clearedByAccidentAndResumedElsewhere() {
        let cleared = move(made, in: "tab-1", from: "asked", to: "empty")
        #expect(cleared.standIn == AgentSeat(pane: "tab-1", session: "empty"))
        let first = OpenAgent(pane: "tab-1", session: "empty")
        let second = OpenAgent(pane: "tab-2", session: "asked")
        #expect(cleared.holder(among: [first]) == "tab-1")
        #expect(cleared.holder(among: [first, second]) == "tab-2")
        #expect(cleared.holder(among: [second]) == "tab-2")
        #expect(cleared.holder(among: []) == nil)
    }

    @Test("After /clear and a relaunch the new conversation, resumed in a pane with another id, answers")
    func clearedAndRelaunched() {
        let cleared = move(made, in: "tab-1", from: "asked", to: "next")
        #expect(cleared.holder(among: [OpenAgent(pane: "tab-9", session: "next")]) == "tab-9")
        let again = move(cleared, in: "tab-9", from: "next", to: "third")
        #expect(
            again
                == AgentRequester(pane: "tab-1", session: "asked", standIn: AgentSeat(pane: "tab-9", session: "third"))
        )
    }

    @Test("Another conversation opened in the same tab stands in until the one that asked is back there")
    func otherConversationInTheTab() {
        let moved = move(made, in: "tab-1", from: "asked", to: "other")
        #expect(moved.holder(among: [OpenAgent(pane: "tab-1", session: "other")]) == "tab-1")
        #expect(move(moved, in: "tab-1", from: "other", to: "asked") == made)
    }

    @Test("The tab of the conversation that asked answers before its stand-in is noted")
    func standInNotNotedYet() {
        #expect(made.holder(among: [OpenAgent(pane: "tab-1", session: "next")]) == "tab-1")
    }

    @Test("Once another tab stood in, the first tab's own later conversation does not")
    func firstTabGoesItsOwnWay() {
        let first = OpenAgent(pane: "tab-1", session: "empty")
        let cleared = move(made, in: "tab-1", from: "asked", to: "empty")
        let moved = move(cleared, in: "tab-2", from: "asked", to: "later", besides: [first])
        #expect(moved.standIn == AgentSeat(pane: "tab-2", session: "later"))
        #expect(moved.holder(among: [first]) == nil)
        #expect(
            move(moved, in: "tab-1", from: "empty", to: "more").standIn == AgentSeat(pane: "tab-2", session: "later")
        )
    }

    @Test("Of two panes on one conversation the one that asked answers, else always the same one")
    func twoPanesOnOneConversation() {
        let one = OpenAgent(pane: "tab-0", session: "asked")
        let own = OpenAgent(pane: "tab-1", session: "asked")
        let two = OpenAgent(pane: "tab-2", session: "asked")
        #expect(made.holder(among: [one, own, two]) == "tab-1")
        #expect(made.holder(among: [two, one]) == "tab-0")
    }

    @Test("A fork of the conversation another pane still runs does not take its place")
    func forkBesideTheRunningOne() {
        let own = OpenAgent(pane: "tab-1", session: "asked")
        #expect(move(made, in: "tab-2", from: "asked", to: "fork", besides: [own]) == made)
        #expect(move(made, in: "tab-2", from: "asked", to: "fork").standIn == AgentSeat(pane: "tab-2", session: "fork"))
    }

    @Test("An agent that runs goes before one whose pane only shows how it ended")
    func exitedPaneComesLast() {
        let ended = OpenAgent(pane: "tab-1", session: "asked", hasExited: true)
        let resumed = OpenAgent(pane: "tab-2", session: "asked")
        #expect(made.holder(among: [ended, resumed]) == "tab-2")
        #expect(made.holder(among: [ended]) == "tab-1")
    }

    @Test("A request of an older marker without a pane or a session finds its agent by what it has")
    func olderMarkers() {
        let open = [OpenAgent(pane: "tab-1", session: "asked"), OpenAgent(pane: "tab-2", session: nil)]
        #expect(AgentRequester(session: "asked").holder(among: open) == "tab-1")
        #expect(AgentRequester(pane: "tab-2").holder(among: open) == "tab-2")
        #expect(AgentRequester().holder(among: open) == nil)
    }
}
