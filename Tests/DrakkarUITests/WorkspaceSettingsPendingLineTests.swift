import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: the line over commands waiting for Allow")
struct WorkspaceSettingsPendingLineTests {
    private static let moved = "Moved from .drakkar/workspace.json · waiting for Allow"

    private func line(_ authors: [PendingWorkspaceCommands.Command: PendingWorkspaceCommands.Author]) throws -> String {
        let pending = try #require(
            PendingWorkspaceCommands(authors: authors, setup: "make up", teardown: "make down", fullSetup: "make full")
        )
        let awaiting = WorkspaceCommandsAwaitingAllow(
            by: pending.by,
            commands: WorkspaceCommands(setup: "make up", teardown: "make down", fullSetup: "make full")
        )
        return WorkspaceSettingsView.pendingText(awaiting)
    }

    @Test("Moved from the file only while every command that waits moved from it")
    func movedOnlyWhenAllMoved() throws {
        #expect(try line([.setup: .projectFile]) == Self.moved)
        #expect(try line([.setup: .projectFile, .teardown: .projectFile]) == Self.moved)
        #expect(try line([.setup: .projectFile, .teardown: .agent(.claude)]) == "Waiting for Allow")
        #expect(try line([.teardown: .agent(.claude)]) == "Waiting for Allow")
        #expect(try line([.fullSetup: .projectFile]) == Self.moved)
        #expect(try line([.setup: .projectFile, .fullSetup: .agent(.claude)]) == "Waiting for Allow")
    }
}
