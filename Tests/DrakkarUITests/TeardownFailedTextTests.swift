import DrakkarModel
import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Teardown failed: Workspace settings rows and the Undo after Delete")
struct TeardownFailedTextTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static func run(_ result: WorkspaceCommandRun.Result, endedAt ended: Date) -> WorkspaceCommandRun {
        WorkspaceCommandRun(
            command: "make down",
            started: ended.addingTimeInterval(-4),
            duration: 4,
            result: result,
            output: ""
        )
    }

    @Test("A row says how the teardown ended and when: just now, minutes ago, then yesterday with the time")
    func rowLine() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let line = { (result: WorkspaceCommandRun.Result, ago: TimeInterval) in
            WorkspaceSettingsForm.failedTeardownLine(
                Self.run(result, endedAt: now.addingTimeInterval(-ago)),
                now: now,
                calendar: Self.calendar
            )
        }
        #expect(line(.failed(status: 1), 20) == "exit 1 · just now")
        #expect(line(.failed(status: 1), 150) == "exit 1 · 2 min ago")
        #expect(line(.couldNotStart(reason: "no shell"), 150) == "did not start · 2 min ago")
        let yesterday = Date(timeIntervalSince1970: 1_800_000_000 - 86_400)
        let parts = Self.calendar.dateComponents([.hour, .minute], from: yesterday)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        #expect(line(.failed(status: 2), 86_400) == "exit 2 · yesterday \(time)")
    }

    @Test("Undo after Delete says the teardown has not run while it waits for the purge")
    func undoHint() {
        var undo = DeleteUndo(batch: UUID(), name: "ws-3")
        #expect(ReviewCoordinator.undoHint(undo) == nil)
        undo.teardownWaits = true
        #expect(ReviewCoordinator.undoHint(undo) == "Brings the folder and the branch back; teardown has not run yet")
    }
}
