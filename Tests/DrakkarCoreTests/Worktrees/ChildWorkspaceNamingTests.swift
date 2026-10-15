import DrakkarCore
import Foundation
import Testing

struct ChildWorkspaceNamingTests {
    @Test("A free name stays; a taken one gets -2, then -3")
    func freeName() {
        #expect(ChildWorkspaceNaming.freeName("login-form") { _ in false } == "login-form")
        #expect(ChildWorkspaceNaming.freeName("login-form") { $0 == "login-form" } == "login-form-2")
        let taken: Set = ["login-form", "login-form-2"]
        #expect(ChildWorkspaceNaming.freeName("login-form", taken: taken.contains) == "login-form-3")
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
