import DrakkarModel
import Foundation

struct WorktreeAdds: Equatable {
    // A command sent to the background returns before git made the copy.
    private static let graceAfterEnd: TimeInterval = 10
    // Claude Code lets a command run ten minutes at most.
    private static let longestRun: TimeInterval = 600
    private static let clockSlack: TimeInterval = 1
    private static let mostKept = 64

    private struct Run: Equatable {
        var pane: String
        var subagent: String?
        var session: String
        var start: Date
        var end: Date?

        func mayHaveAdded(at moment: Date) -> Bool {
            let last = end.map { $0 + graceAfterEnd } ?? start + longestRun
            return start - clockSlack <= moment && moment <= last
        }
    }

    private var runs: [Run] = []

    mutating func record(_ event: AgentEvent) {
        guard let pane = event.paneID else { return }
        let moment = event.receivedAt ?? Date()
        if event.worktreeAdd == .started {
            let run = Run(pane: pane, subagent: event.subagentID, session: event.sessionID, start: moment)
            runs = (runs + [run]).suffix(Self.mostKept)
        } else if event.worktreeAdd == .ended || event.endsTurn {
            for index in runs.indices
            where runs[index].end == nil && runs[index].pane == pane && runs[index].subagent == event.subagentID {
                runs[index].end = moment
            }
        }
    }

    func onlyMaker(ofWorktreeAddedAt moment: Date) -> AgentRequester? {
        let candidates = runs.filter { $0.mayHaveAdded(at: moment) }
        guard let last = candidates.last, candidates.allSatisfy({ $0.pane == last.pane }) else { return nil }
        return AgentRequester(pane: last.pane, session: last.session)
    }
}
