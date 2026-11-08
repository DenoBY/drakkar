import DrakkarModel
import Foundation
import Testing

@Suite("Agent edit scope")
struct AgentEditScopeTests {
    @Test("A folder contains itself and what lies under it, not a sibling with the same start")
    func contains() {
        #expect(AgentEditScope.contains("/w/ws-3", "/w/ws-3"))
        #expect(AgentEditScope.contains("/w/ws-3/", "/w/ws-3/a/b.swift"))
        #expect(!AgentEditScope.contains("/w/ws-3", "/w/ws-30/a.swift"))
        #expect(!AgentEditScope.contains("/w/ws-3", "/w"))
        #expect(AgentEditScope.contains("/", "/anything"))
    }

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
