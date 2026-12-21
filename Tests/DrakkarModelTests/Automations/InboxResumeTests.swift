import DrakkarModel
import Testing

@Suite("Whether the agent of an Inbox item may go on in a terminal")
struct InboxResumeTests {
    private func refusal(_ session: String?, inUse: Bool = false, answer: Bool = false) -> InboxResumeRefusal? {
        let facts = InboxResumeFacts(session: session, isInUse: inUse, hasWaitingAnswer: answer)
        do throws(InboxResumeRefusal) {
            _ = try facts.freeSession(of: "Nightly")
            return nil
        } catch {
            return error
        }
    }

    @Test("A session nothing holds is free")
    func free() throws {
        let facts = InboxResumeFacts(session: "s1", isInUse: false, hasWaitingAnswer: false)
        #expect(try facts.freeSession(of: "Nightly") == "s1")
    }

    @Test("A run that told no session and is over leaves nothing to resume")
    func noSession() {
        #expect(refusal(nil) == .noSession)
        #expect(refusal(nil, answer: true) == .noSession)
        #expect(!InboxResumeFacts(session: nil, isInUse: false, hasWaitingAnswer: false).hasSession)
    }

    @Test("A run under way holds its session, told or not yet")
    func running() {
        #expect(refusal("s1", inUse: true) == .stillRunning(automation: "Nightly"))
        #expect(refusal(nil, inUse: true) == .stillRunning(automation: "Nightly"))
        #expect(InboxResumeFacts(session: nil, isInUse: true, hasWaitingAnswer: false).hasSession)
    }

    @Test("A waiting answer is named before the run it started")
    func answer() {
        #expect(refusal("s1", answer: true) == .answerOnItsWay)
        #expect(refusal("s1", inUse: true, answer: true) == .answerOnItsWay)
    }

    @Test("Each refusal has the words the window and the agent's terminal show")
    func words() {
        #expect(InboxResumeRefusal.noSession.sentence == "This run left no session to go on with.")
        #expect(
            InboxResumeRefusal.answerOnItsWay.sentence
                == "Your answer is on its way to the agent, so it can't go on in a terminal."
        )
        #expect(
            InboxResumeRefusal.stillRunning(automation: "Nightly").sentence
                == "Nightly is still running, so its agent can't go on in a terminal yet."
        )
        #expect(InboxResumeRefusal.automationGone("Nightly").sentence == "Nightly is gone.")
        #expect(
            InboxResumeRefusal.waitsForAllow(automation: "Nightly").sentence
                == "Nightly changed and waits for Allow, so its agent can't go on."
        )
        #expect(InboxResumeRefusal.unusableID.sentence == "This session can't be continued.")
        #expect(InboxResumeRefusal.noAdapter(agent: "claude").sentence == "claude can't go on in a terminal.")
    }
}
