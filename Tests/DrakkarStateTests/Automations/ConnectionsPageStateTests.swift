import DrakkarCore
import DrakkarModel
import Testing

@testable import DrakkarState

@MainActor
@Suite("What Settings › Connections keeps of a renamed connection")
struct ConnectionsPageStateTests {
    @Test("A renamed plain secret keeps showing its value under its new env name, a server under its secrets' names")
    func valuesFollowARename() {
        let state = ConnectionsPageState()
        state.noteValue("DEPLOY_TOKEN", of: "DEPLOY_TOKEN")
        state.noteValue("TRACKER_KEY", of: "tracker")

        state.follow([
            ConnectionRename(from: "DEPLOY_TOKEN", to: "prod.RELEASE_TOKEN"),
            ConnectionRename(from: "tracker", to: "prod.issues"),
        ])

        #expect(state.values["prod.RELEASE_TOKEN"] == ["RELEASE_TOKEN"])
        #expect(state.values["prod.issues"] == ["TRACKER_KEY"])
        #expect(state.values["DEPLOY_TOKEN"] == nil && state.values["tracker"] == nil)
    }
}
