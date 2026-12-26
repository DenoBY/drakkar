/// What a change of an agent's turn means for the Delete of its own workspace it deferred to the end of its turn, as
/// `merge_workspace` with `delete` does: deleting the workspace mid-turn would end the call.
///
/// The turn is over when it ended or failed with no background subagent or other task it waits for running, and after
/// an ended turn once no workspace it created holds it; the user's new prompt or the end of the session first means the
/// turn ended otherwise. The prompt that wakes the agent with a background task's result continues the turn. Whoever
/// keeps the Delete takes the same step after the same event or fact.
package enum DeferredDeleteStep: Sendable, Hashable {
    /// The turn goes on: the Delete waits.
    case waits
    /// The turn is over: the Delete runs, after the same checks as one after a merge.
    case runs
    /// The turn ended without finishing: the user prompted, the session ended, or a workspace the agent created failed
    /// and made the end an error. The workspace stays merged.
    case drops

    /// The step at an end of the turn that ended as `outcome`: in error the agent's task is not finished.
    package static func ending(_ outcome: TurnOutcome) -> Self {
        outcome == .error ? .drops : .runs
    }

    /// The step after a count of the workspaces the agent created changed its hold as `change` says: their release
    /// ends a turn the agent waited for them in.
    package static func after(_ change: ChildHoldsChange) -> Self {
        guard case .released(let outcome?) = change else { return .waits }
        return ending(outcome)
    }
}

extension AgentTurn {
    /// The step after the agent's own `event`, taken with its end of turn `outcome`, ``TurnOutcome/goesOn`` when it
    /// ended none.
    package func deferredDeleteStep(after event: AgentEvent, outcome: TurnOutcome) -> DeferredDeleteStep {
        guard event.subagentID == nil else { return .waits }
        switch event.kind {
        case .turnEnded, .turnFailed, .limitReached:
            // Deleting the workspace would end them: the last subagent's end ends the turn (`wakeLapsed`), or the
            // agent's next end of turn after it takes up their results, such as one it wakes with in a moment.
            if background.hasWork || background.wakeExpected { return .waits }
            // The agent waits for the workspaces it created: the last one's release ends the turn.
            if case .turnEnded = event.kind, hold.workspaces > 0 { return .waits }
            return .ending(outcome)
        case .promptSubmitted(by: .user, _, _), .sessionEnded:
            return .drops
        default:
            return .waits
        }
    }

    /// The step after `fact`, a wait that a check found over, which changed the turn and ended it as `outcome`.
    ///
    /// While workspaces the agent created hold it, their release ends the turn instead.
    package func deferredDeleteStep(afterWait fact: AgentTurnFact, outcome: TurnOutcome) -> DeferredDeleteStep {
        guard hold.workspaces == 0 else { return .waits }
        switch fact {
        case .wakeLapsed:
            return .ending(outcome)
        case .tasksExpired, .serversFound:
            // A check that found work still going ends nothing.
            guard status == .done || outcome != .goesOn else { return .waits }
            return .ending(outcome)
        default:
            return .waits
        }
    }
}
