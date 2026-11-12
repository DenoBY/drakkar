import Foundation
import Testing

@testable import DrakkarState

/// A move the cleanup of the machines' journals found with its source's copy kept: one row in the bell.
@MainActor
@Suite(.hangGuard)
struct MoveStayedTests {
    @Test("A move whose machine kept its copy says in the bell that the changes stayed there, and why")
    func stayedChangesInTheBell() async {
        let harness = Harness()
        _ = await harness.open()
        // In the background, a notice goes to the history at once.
        harness.store.isActive = false
        let move = StayedMove(
            id: UUID(),
            workspace: "fix-reattach",
            machine: "dev-1",
            reason: "src/conn.swift changed during the move."
        )

        harness.store.moveCleanup.stayed(move)

        #expect(
            harness.store.noticeCenter.history.map(\.content) == [
                .message(
                    NoticeMessage(
                        .waiting,
                        title: "fix-reattach: changes stayed on dev-1",
                        detail: "src/conn.swift changed during the move."
                    )
                )
            ]
        )
    }
}
