import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@Suite("New workspace form")
@MainActor
struct NewWorkspaceFormTests {
    @Test("Use … offers the first numbered name whose branch is free")
    func freeBranchName() async {
        let harness = Harness(repository: FakeRepository(branches: ["feature/login", "feature/login-2"]))
        let project = await harness.open()
        #expect(await project.creations.freeBranchName(type: "feature", name: "Login") == "login-3")
        #expect(await project.creations.freeBranchName(type: "fix", name: "Login") == "login-2")
        #expect(await project.creations.freeBranchName(type: nil, name: "!!!") == nil)
    }

    @Test("The preview folder is the workspace's under the project's workspaces folder")
    func previewFolder() async {
        let harness = Harness()
        let project = await harness.open()
        let folder = project.creations.newWorkspaceFolder(named: "ws-4")
        #expect(folder?.lastPathComponent == "ws-4")
        #expect(folder?.deletingLastPathComponent().lastPathComponent == Settings.inRepositoryDefaultWorktreesFolder)
    }
}
