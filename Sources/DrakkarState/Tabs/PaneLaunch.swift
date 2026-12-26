import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

@Observable
package final class PaneLaunch {
    /// Set when the agent's program was not found.
    package internal(set) var agentMissing: AgentMissing?
    /// When the terminal last refused to start in the pane; `nil` while it runs or has not tried yet.
    package internal(set) var failure: Date?
    /// Why the server of a pane's agent did not start it, with ``failure``; `nil` for this Mac's panes.
    package internal(set) var serverFailure: ServerStartFailure?
    /// When the server of the pane's agent restarted and its session ended with it, as the attach broker saw it: the
    /// pane tells Lost rather than an exit; `nil` for an agent that ended by itself, and on this Mac.
    package internal(set) var endedWithMachine: Date?
    /// The agent start waiting for its host's answer; a later start replaces it, and the earlier answer is dropped.
    @ObservationIgnored var attempt: UUID?
    /// The start that never ran because the agent could not be launched, such as a request with its
    /// prompt; Restart and choosing the agent's program run it instead of a blank session.
    @ObservationIgnored var unlaunched: AgentStart?
    @ObservationIgnored var awaitedSession: AwaitedSession?
    /// The saved state of a pane brought back while its server does not answer: it starts as that once the server
    /// answers, and is saved as that until then.
    @ObservationIgnored var waiting: PaneState?

    func awaitSession(of start: AgentStart) {
        guard start.runningSession == nil else {
            awaitedSession = nil
            return
        }
        // A fork that did not start and is tried again still goes on with the session it left.
        if case .fork(let old, _) = start, awaitedSession == .goingOn(from: old) { return }
        awaitedSession = .new
    }
}

enum AwaitedSession: Hashable {
    case new
    /// A fork of a session that runs elsewhere, which this pane was to go on with.
    case goingOn(from: String)
}

/// Why an agent could not start in a pane: its program was not found.
package struct AgentMissing: Sendable, Hashable {
    /// The path from Settings when that one is wrong; `nil` when the lookup found nothing.
    package var configuredPath: String?
    /// How the program was looked up, such as `zsh -l -c 'command -v claude'`.
    package var lookup: String
}

/// Why a server did not start a pane's agent, as the strip under the pane says it.
package enum ServerStartFailure: Hashable, Sendable {
    /// The server has no program of the agent: its setup installs it.
    case agentNotInstalled
    /// The server refused otherwise, in its words.
    case refused(String)

    /// The failure of a start the server answered with `error`.
    init(_ error: HostError) {
        if case .agentSetup(_, .notInstalled) = error {
            self = .agentNotInstalled
        } else {
            self = .refused(ErrorText.of(error))
        }
    }
}
