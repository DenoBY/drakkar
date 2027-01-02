import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

struct WorkedWorktreesTests {
    @Test func movesDuringALookMakeOneMoreFromTheStateBeforeTheFirst() {
        func state(_ folder: String) -> Set<AgentWorkFolders> {
            var turn = AgentTurn()
            let event = AgentEvent(
                agent: .impliedAgent,
                sessionID: "s1",
                workFolders: [folder],
                kind: .working(activity: nil)
            )
            turn.apply(event, ask: nil, limitResetsAt: nil, now: Date())
            return [turn.workFolders]
        }
        let (first, second, third) = (state("/a"), state("/b"), state("/c"))
        let worked = WorkedWorktrees()
        #expect(worked.moved(in: "p", from: first))
        #expect(!worked.moved(in: "p", from: second))
        #expect(worked.moved(in: "q", from: third))
        #expect(worked.next(in: "p") == first)
        #expect(!worked.moved(in: "p", from: second))
        #expect(!worked.moved(in: "p", from: third))
        #expect(worked.next(in: "p") == second)
        #expect(worked.next(in: "p") == nil)
        #expect(worked.moved(in: "p", from: third))
    }
}
