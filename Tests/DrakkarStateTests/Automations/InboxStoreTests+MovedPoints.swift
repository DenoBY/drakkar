import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

extension InboxStoreTests {
    @Test("A point whose workspace moved to another machine follows it there and stays taken")
    func pointFollowsMovedWorkspace() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .newWorkspace, fixture)
        let before = try #require(agent.taken)
        let folder = URL(filePath: try #require(before.workspacePath), directoryHint: .isDirectory)
        let moved = URL(filePath: "/home/dev/.drakkar/worktrees/sundial/fix-the-500/", directoryHint: .isDirectory)
        let root = URL(filePath: "/home/dev/projects/sundial/", directoryHint: .isDirectory)

        fixture.inbox.workspaceMoved(from: folder, to: moved, projectRoot: root)

        let after = try #require(agent.taken)
        #expect(after.workspacePath == moved.path(percentEncoded: false))
        #expect(after.projectPath == root.path(percentEncoded: false))
        #expect(after.workspace == before.workspace)
        #expect(after.sessionID == before.sessionID)
        // Its pane opens anew there.
        #expect(after.paneID == nil)
        // This Mac's disk says nothing of a folder of another machine: the point is not freed.
        await fixture.inbox.reconcileTakenPoints()
        #expect(agent.taken?.workspacePath == moved.path(percentEncoded: false))
    }
}
