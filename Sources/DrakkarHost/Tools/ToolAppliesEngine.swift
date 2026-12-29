import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol ToolAppliesEngine: AreaEngine {
    var toolApplies: ToolApplies { get }
    var windowClient: String? { get }

    func publish(_ body: HostEventBody, key: String)

    func runSetupAnswer(_ words: RunSetupWords, _ outcome: WorkspaceToolApplied.Outcome) async -> AgentToolAnswer
    func trialReported(_ words: TrialWords, _ outcome: WorkspaceToolApplied.Outcome) async -> AgentToolAnswer
    func trialOutlasted(_ words: TrialWords) -> AgentToolAnswer
    func trialsClientGone(_ origin: String)

    func addProjectAnswer(_ words: AddProjectWords, _ outcome: WorkspaceToolApplied.Outcome) async -> AgentToolAnswer
    func createReported(_ words: CreateWords, _ outcome: WorkspaceToolApplied.Outcome, rows: WorkspaceRowsFacts?)
        async -> AgentToolAnswer
    func createFailedLate(_ apply: UUID, path: URL, reason: String, origin: String?) -> AgentToolAnswer
    func createsClientGone(_ origin: String)
}

extension HostEngine: ToolAppliesEngine {
    var toolApplies: ToolApplies { tools.applies }

    func windowApplied(_ applied: WorkspaceToolApplied, by origin: String) {
        toolApplies.windowTold(applied, by: origin)
    }

    func runSetupAnswer(_ words: RunSetupWords, _ outcome: WorkspaceToolApplied.Outcome) async -> AgentToolAnswer {
        await tools.settings.runSetupAnswer(words, outcome, on: self)
    }

    func trialReported(_ words: TrialWords, _ outcome: WorkspaceToolApplied.Outcome) async -> AgentToolAnswer {
        await tools.settings.trialReported(words, outcome, on: self)
    }

    func trialOutlasted(_ words: TrialWords) -> AgentToolAnswer { tools.settings.trialOutlasted(words) }

    func trialsClientGone(_ origin: String) { tools.settings.trialsClientGone(origin) }

    func addProjectAnswer(_ words: AddProjectWords, _ outcome: WorkspaceToolApplied.Outcome) async -> AgentToolAnswer {
        await creations.addProjectAnswer(words, outcome, on: self)
    }

    func createReported(_ words: CreateWords, _ outcome: WorkspaceToolApplied.Outcome, rows: WorkspaceRowsFacts?)
        async -> AgentToolAnswer
    {
        await creations.createReported(words, outcome, rows: rows, on: self)
    }

    func createFailedLate(_ apply: UUID, path: URL, reason: String, origin: String?) -> AgentToolAnswer {
        creations.createFailedLate(apply, path: path, reason: reason, origin: origin)
    }

    func createsClientGone(_ origin: String) { creations.createsClientGone(origin, on: self) }
}
