import DrakkarModel
import Foundation
import Testing

/// Which trash entries a sweep purges: what an earlier run left once its Undo is over, what this run left only past the
/// longer age, never one whose teardown failed.
@Suite("Trash sweep rule")
struct TrashSweepRuleTests {
    private let launched = Date(timeIntervalSince1970: 1_000_000)
    private let undo: TimeInterval = 120
    private let maxAge: TimeInterval = 600

    private func record(deletedAt: Date) -> TrashedWorktree {
        TrashedWorktree(
            entry: "ws-1",
            originalPath: "/projects/workspaces/ws-1",
            trashFolder: "/projects/workspaces/.trash",
            projectRoot: "/projects/app",
            commonDir: "/projects/app/.git",
            gitdirID: "ws-1",
            branch: "feature/a",
            branchTip: nil,
            deleteBranch: nil,
            deletedAt: deletedAt,
            batch: UUID(),
            sequence: 0
        )
    }

    private func sweepable(_ record: TrashedWorktree, at now: Date) -> Bool {
        record.isSweepable(now: now, launched: launched, undo: undo, maxAge: maxAge)
    }

    @Test("An earlier run's entry goes once its Undo is over, another Drakkar's Undo may still run before")
    func earlierRun() {
        let left = record(deletedAt: launched.addingTimeInterval(-10))
        #expect(!sweepable(left, at: left.deletedAt.addingTimeInterval(undo - 1)))
        #expect(sweepable(left, at: left.deletedAt.addingTimeInterval(undo)))
    }

    @Test("This run's entry waits the longer age: its Delete may still be writing records")
    func thisRun() {
        let own = record(deletedAt: launched.addingTimeInterval(5))
        #expect(!sweepable(own, at: own.deletedAt.addingTimeInterval(undo)))
        #expect(sweepable(own, at: own.deletedAt.addingTimeInterval(maxAge)))
    }

    @Test("An entry whose teardown failed waits for the user, however old")
    func failedTeardown() {
        var failed = record(deletedAt: launched.addingTimeInterval(-3600))
        failed.failedTeardown = WorkspaceCommandRun(
            command: "make down",
            started: failed.deletedAt,
            duration: 1,
            result: .failed(status: 2),
            output: "broken"
        )
        #expect(!sweepable(failed, at: launched.addingTimeInterval(3600)))
    }
}
