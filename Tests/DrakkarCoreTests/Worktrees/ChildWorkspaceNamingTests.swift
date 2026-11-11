import DrakkarCore
import DrakkarModel
import Foundation
import Testing

struct ChildWorkspaceNamingTests {
    @Test("ws-N is the numbered name of a workspace made without one; other names are not")
    func numbered() {
        #expect(ChildWorkspaceNaming.isNumbered("ws-4"))
        #expect(ChildWorkspaceNaming.isNumbered("WS-12"))
        #expect(!ChildWorkspaceNaming.isNumbered("ws-"))
        #expect(!ChildWorkspaceNaming.isNumbered("ws-4-fix"))
        #expect(!ChildWorkspaceNaming.isNumbered("ws-\u{0663}"))
        #expect(!ChildWorkspaceNaming.isNumbered("login-form"))
    }

    @Test("An offered type is kept in its Settings spelling; an unknown one becomes the first offered")
    func branchType() {
        let offered = ["feature", "fix", "docs"]
        #expect(ChildWorkspaceNaming.branchType("Fix", offered: offered) == "fix")
        #expect(ChildWorkspaceNaming.branchType("test", offered: offered) == "feature")
        #expect(ChildWorkspaceNaming.branchType(nil, offered: offered) == "feature")
        #expect(ChildWorkspaceNaming.branchType("fix", offered: []) == nil)
    }

    @Test("The name becomes kebab-case of at most 40 characters; without letters it comes from the task")
    func name() {
        #expect(ChildWorkspaceNaming.name("Login Form", task: "x") == "login-form")
        let long = ChildWorkspaceNaming.name(String(repeating: "token ", count: 20), task: "x")
        #expect(long.count <= ChildWorkspaceNaming.maxNameLength)
        #expect(ChildWorkspaceNaming.name("!!!", task: "Refresh tokens") == "refresh-tokens")
        #expect(ChildWorkspaceNaming.name("", task: "…") == ChildWorkspaceNaming.fallbackName)
    }
}
