import DrakkarModel
import Foundation
import Testing

@Suite("Agent edit scope")
struct AgentEditScopeTests {
    @Test("The refusal names the file, the workspace and every folder it may edit")
    func refusal() {
        let scope = AgentEditScope(
            name: "login-form",
            folders: [URL(filePath: "/w/ws-3/"), URL(filePath: "/links/ws-3/frontend/")]
        )
        let reason = scope.refusal(of: "/repo/a.swift")
        #expect(reason.contains("/repo/a.swift is outside workspace login-form"))
        #expect(reason.contains("only files in /w/ws-3, /links/ws-3/frontend;"))
    }
}
