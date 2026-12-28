/// How far the agent's answer to the user's last prompt is.
///
/// Whoever holds the agent after its turn (its subagents, shells, monitors, crons, the workspaces it created), the end
/// of the turn the user's prompt started is news: they may have left to do something else until the answer. A turn its
/// background work or another agent woke is none of theirs.
package enum UserAnswer: Sendable, Hashable {
    case none
    case awaited
    case ready
    case told
    case toldBeforeWake
}

package struct AgentTurnNews: Sendable, Hashable {
    package var reachedOwnLimit = false
    package var answersUser = false
    package var repeatsAnswer = false

    package init(reachedOwnLimit: Bool = false, answersUser: Bool = false, repeatsAnswer: Bool = false) {
        self.reachedOwnLimit = reachedOwnLimit
        self.answersUser = answersUser
        self.repeatsAnswer = repeatsAnswer
    }
}

extension AgentTurn {
    /// An answer waits while the agent is about to wake with work that just ended, or a subagent asks the user: the
    /// status after that tells it, instead of two notices in a row or one in place of the question.
    package mutating func takeNews() -> AgentTurnNews {
        let status = displayStatus
        var news = AgentTurnNews(reachedOwnLimit: reachedLimit)
        reachedLimit = false
        switch userAnswer {
        case .ready where status.isHeldByRunningWork:
            news.answersUser = true
            userAnswer = .told
        case .ready where !status.isBusy:
            news.answersUser = status == .done || (status.isLimit && !news.reachedOwnLimit)
            userAnswer = news.answersUser ? .told : .none
        case .told, .toldBeforeWake:
            news.repeatsAnswer = userAnswer == .told && status == .done
            let isReplacedByNews = status == .needsYou || status.isFailure || news.reachedOwnLimit
            if isReplacedByNews { userAnswer = .none }
        default:
            break
        }
        return news
    }

    package var answerMayBeUnseen: Bool {
        userAnswer == .told || userAnswer == .toldBeforeWake
    }

    mutating func followAnswer(_ event: AgentEvent) {
        if event.isUserPrompt {
            userAnswer = startsWithPrompt && isLaunchedByAgent ? .none : .awaited
        } else if event.endsSession {
            userAnswer = .none
        } else if event.isPrompt {
            let userStoppedTheTurn = userAnswer == .awaited && !ownStatus.isBusy
            if userStoppedTheTurn { userAnswer = .none }
            if userAnswer == .told { userAnswer = .toldBeforeWake }
        } else if event.endsTurn {
            switch userAnswer {
            case .awaited: userAnswer = .ready
            case .told: userAnswer = .toldBeforeWake
            case .none, .ready, .toldBeforeWake: break
            }
        }
    }
}

extension AgentStatus {
    fileprivate var isHeldByRunningWork: Bool {
        isWaiting && self != .waiting(agents: 0)
    }
}
