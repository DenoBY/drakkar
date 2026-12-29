import DrakkarModel
import Testing

@Suite("Agent start")
struct AgentStartTests {
    @Test(
        "The session ids of Claude and Codex are taken, a word an agent's program could read as an option is not",
        arguments: [
            ("7f3a2c1e-4b6d-4e0a-9c3f-2a1b0c9d8e7f", true),
            ("01a2afab-6772-7133-9368-21f24950978b", true),
            ("--dangerously-skip-permissions", false),
            ("", false),
        ]
    )
    func onlyUUIDs(id: String, isTaken: Bool) {
        #expect(AgentStart.resume(sessionID: id).namesOnlyUUIDs == isTaken)
        #expect(AgentStart.fork(sessionID: id).namesOnlyUUIDs == isTaken)
    }
}
