import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An apply whose window has not reported yet.
struct PendingApply: Sendable {
    /// The client whose window applies it.
    let origin: String
    /// The pane of the agent whose call it is.
    let agentID: String
    let words: ApplyWords
    let since: ContinuousClock.Instant
}

/// What the engine words a window's report of an apply by.
enum ApplyWords: Sendable {
    case runSetup(RunSetupWords)
    case addProject(AddProjectWords)
    case trial(TrialWords)
    case create(CreateWords)
}

enum WindowWord: Sendable {
    case told(WorkspaceToolApplied.Outcome)
    case silent
    case nobody
}

private struct AskedWindow {
    let client: String
    let told: CheckedContinuation<WindowWord, Never>
}

/// The answer to a window's report of an apply.
struct AnsweredApply: Sendable {
    let origin: String
    let answer: Task<AgentToolAnswer, Never>
    let since: ContinuousClock.Instant
}

/// What this Mac's window tells of an agent's call whose answer it may apply: what only the window shows of the
/// caller's project, and which client it is.
struct WindowCall: Sendable {
    let origin: String
    let agentID: String
    let rows: WorkspaceRowsFacts
}

/// What the engine had clients' windows apply for their agents' tools, until each window reports what came of it, and
/// the answers to those reports.
///
/// Agents' tools whose effect only this Mac's window can apply, such as a setup on a workspace's row with its strip,
/// Stop and log, a project added as the row's Add project does, or a trial workspace made as the user's are: the engine
/// decides and answers with what to apply (`AgentToolAnswer.apply`); the window applies it once, on the answer it got,
/// and reports what came of it under the apply's id (`AgentToolParams.applied`), which the engine words for the agent. A
/// repeated report, as after a lost answer, gets the same answer; a report of an apply the engine no longer keeps, after
/// its lifetime or once its client went, gets `callForgotten`. A trial reports that it still runs, and again once it is
/// made: its apply is kept until then (`SettingsTools+Trials`), and so are the children of `create_workspaces` until
/// the window tells how each got on (`WorkspaceCreations+Window`).
///
/// It lives on its engine's actor: what reads or changes it takes that engine.
final class ToolApplies {
    /// How long an apply waits for its window's report, and an answer is kept for a repeat of the report.
    var lifetime: Duration = .seconds(600)
    /// What the engine decided of each apply whose window has not reported yet, by the apply's id.
    private(set) var pending: [UUID: PendingApply] = [:]
    /// The answers to the windows' reports, by the apply's id.
    private(set) var answered: [UUID: AnsweredApply] = [:]
    private var asked: [UUID: AskedWindow] = [:]
    var windowLimit: Duration = .seconds(120)

    /// The answer that has the window of `window` apply `apply`, kept with `words` until the window reports.
    func applying(_ apply: WorkspaceToolApply, words: ApplyWords, for window: WindowCall) -> AgentToolAnswer {
        forgetOld()
        pending[apply.id] = PendingApply(
            origin: window.origin,
            agentID: window.agentID,
            words: words,
            since: .now
        )
        return AgentToolAnswer(text: "", apply: apply)
    }

    func ask(_ apply: WorkspaceToolApply, on engine: isolated some ToolAppliesEngine) async -> WindowWord {
        guard let client = engine.windowClient else { return .nobody }
        let limit = windowLimit
        return await withCheckedContinuation { (told: CheckedContinuation<WindowWord, Never>) in
            asked[apply.id] = AskedWindow(client: client, told: told)
            engine.publish(.windowApply(WindowApply(apply: apply, client: client)), key: apply.id.uuidString)
            engine.background.follow { [weak engine] in
                guard (try? await Task.sleep(for: limit)) != nil else { return }
                await engine?.isolated { $0.toolApplies.endAsk(apply.id, with: .silent) }
            }
        }
    }

    func askWindow(toActOnSetup act: WorkspaceToolApply.ActOnSetup, on engine: isolated some ToolAppliesEngine)
        async throws(HostError)
    {
        switch await ask(.actOnSetup(act), on: engine) {
        case .told(.setupActedOn(true)): return
        case .told: throw .refused(.setupMovedOn)
        case .silent, .nobody: throw .refused(.windowGone)
        }
    }

    func windowTold(_ applied: WorkspaceToolApplied, by origin: String) {
        guard asked[applied.id]?.client == origin else { return }
        endAsk(applied.id, with: .told(applied.outcome))
    }

    private func endAsk(_ id: UUID, with word: WindowWord) {
        asked.removeValue(forKey: id)?.told.resume(returning: word)
    }

    /// Answers the report `applied` of the client `origin` for the agent of the pane `agentID`, with what its window
    /// shows of the caller's project now, `rows`.
    func answer(
        _ applied: WorkspaceToolApplied,
        origin: String?,
        agentID: String,
        rows: WorkspaceRowsFacts?,
        on engine: isolated some ToolAppliesEngine
    ) async -> AgentToolAnswer {
        forgetOld()
        if case .childFailed(let path, let reason) = applied.outcome {
            return engine.createFailedLate(applied.id, path: path, reason: reason, origin: origin)
        }
        let forgotten = AgentToolAnswer(text: WorkspaceToolAction.callForgotten, isError: true)
        if let answered = answered[applied.id] {
            guard answered.origin == origin else { return forgotten }
            return await answered.answer.value
        }
        guard let pending = pending[applied.id], pending.origin == origin, pending.agentID == agentID else {
            return forgotten
        }
        if case .trial(let trial) = pending.words, applied.outcome == .stillRuns {
            return engine.trialOutlasted(trial)
        }
        self.pending[applied.id] = nil
        let answer = Task {
            await engine.toolApplies.answer(pending.words, applied.outcome, rows: rows, on: engine)
        }
        answered[applied.id] = AnsweredApply(origin: pending.origin, answer: answer, since: .now)
        return await answer.value
    }

    /// The answer the agent gets for what came of an apply.
    private func answer(
        _ words: ApplyWords,
        _ outcome: WorkspaceToolApplied.Outcome,
        rows: WorkspaceRowsFacts?,
        on engine: isolated some ToolAppliesEngine
    ) async -> AgentToolAnswer {
        switch words {
        case .runSetup(let run): await engine.runSetupAnswer(run, outcome)
        case .addProject(let add): await engine.addProjectAnswer(add, outcome)
        case .trial(let trial): await engine.trialReported(trial, outcome)
        case .create(let create): await engine.createReported(create, outcome, rows: rows)
        }
    }

    /// Forgets the applies and answers of the client `origin`, gone: none of its windows reports any more.
    func clientGone(_ origin: String, on engine: isolated some ToolAppliesEngine) {
        engine.createsClientGone(origin)
        for (id, ask) in asked where ask.client == origin { endAsk(id, with: .silent) }
        pending = pending.filter { $0.value.origin != origin }
        answered = answered.filter { $0.value.origin != origin }
        engine.trialsClientGone(origin)
    }

    /// Forgets the applies and answers past their lifetime; a trial's apply waits for its window however long the trial
    /// runs, and the children of `create_workspaces` however long their creations take.
    func forgetLost(_ apply: UUID) {
        pending[apply] = nil
    }

    private func forgetOld() {
        let now = ContinuousClock.now
        let kept = lifetime
        pending = pending.filter { pending in
            switch pending.value.words {
            case .trial, .create: true
            case .runSetup, .addProject: now - pending.value.since < kept
            }
        }
        answered = answered.filter { now - $0.value.since < kept }
    }
}
