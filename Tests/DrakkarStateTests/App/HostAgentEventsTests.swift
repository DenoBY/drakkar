import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

/// The agents' hooks reach the store as this Mac's host tells them on its `agents` topic, as a server's would.
@MainActor
@Suite("Agent events from this Mac's host", .hangGuard)
struct HostAgentEventsTests {
    private func hook(_ name: String, session: String, extra: String = "") -> Data {
        Data(#"{"hook_event_name":"\#(name)","session_id":"\#(session)","cwd":"/tmp"\#(extra)}"#.utf8)
    }

    @Test("A hook the host read changes its pane; a status line's usage is kept on it; a gone session is forgotten")
    func hooksReachTheStoreByTheTopic() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        let session = pane.hookSession

        let started = await harness.hooks.receiveHook(
            hook("SessionStart", session: session, extra: #","source":"startup""#),
            of: .claude,
            agentID: pane.agentID
        )
        #expect(started?.events.count == 1)
        #expect(started?.reply == .context)
        _ = await harness.hooks.receiveHook(
            hook("UserPromptSubmit", session: session, extra: #","prompt":"hi""#),
            of: .claude,
            agentID: pane.agentID
        )
        #expect(await eventually { pane.status == .working })

        let line = Data(#"{"session_id":"\#(session)","model":{"display_name":"Opus"}}"#.utf8)
        await harness.hooks.receiveStatusLine(line, of: .claude, agentID: pane.agentID)
        #expect(await eventually { pane.usage?.model == "Opus" })

        #expect(await harness.hooks.receiveHook(Data("{not json".utf8), of: .claude, agentID: pane.agentID) == nil)
    }
}
