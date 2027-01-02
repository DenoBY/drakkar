import DrakkarCore
import DrakkarModel
import Foundation

/// News of a machine the window tells: a workspace moved there, its host started anew under open sessions, Claude's
/// sign-in there expired, something there that waits for the user while its agents work, its link lost and back, its
/// host's failed update, a workspace gone there, what the servers did while this Mac was away.
package enum MachineNotice: Sendable, Hashable {
    /// A workspace went to another machine with its tabs.
    case moved(MovedWorkspace)
    /// The host of `machine` started anew, as after the machine restarted: the sessions of `sessions` panes ended at
    /// `at`, as the user reads it, such as `03:12`.
    case restarted(machine: String, sessions: Int, at: String)
    /// The sign-in of an agent on `machine` expired: the agents of the workspaces named wait, the first one or two by name.
    case signInExpired(AgentKind, machine: String, workspaces: [String])
    /// Something on `machine` waits for the user while its agents work, such as a setup-token close to its end.
    case attention(MachineConcern)
    /// What the servers did while this Mac was off or asleep, all in one.
    case away(AwaySummary)
    /// The link to the server `machine` stayed down past the reconnecting attempts' first round; they go on while
    /// `reconnecting`, else they wait for the user, as when ssh refuses the key.
    case linkLost(machine: String, reconnecting: Bool)
    /// The server `machine`, whose lost link was told, answers again.
    case backOnline(machine: String)
    /// This build's host could not be put on the server `machine`: `reason` says why.
    case updateFailed(machine: String, reason: String)
    /// The folder of the workspace `workspace` on the server `machine` is gone while its tabs are open.
    case workspaceLost(workspace: String, machine: String)

    /// True for a workspace's move: good news, the rest wait for the user.
    package var isMoved: Bool {
        if case .moved = self { true } else { false }
    }

    package var words: (title: String, detail: String?) {
        switch self {
        case .moved(let moved): ("\(moved.workspace) moved to \(moved.machine)", moved.detail)
        case .restarted(let machine, let sessions, let at): ("\(machine) restarted", Self.ended(sessions, at: at))
        case .signInExpired(let agent, let machine, let workspaces):
            ("Sign in to \(agent.displayName) on \(machine)", Self.waiting(workspaces))
        case .attention(let concern): (concern.title, concern.text)
        case .away(let summary): (summary.title, summary.text)
        case .linkLost(let machine, let reconnecting):
            (
                "Lost connection to \(machine)",
                (reconnecting ? "Reconnecting." : "Reconnect it from Machines.") + " Agents there keep working."
            )
        case .backOnline(let machine): ("\(machine) is back online", nil)
        case .updateFailed(let machine, let reason): ("drakkar-host update failed on \(machine)", reason)
        case .workspaceLost(let workspace, let machine):
            (
                "\(workspace) is gone on \(machine)",
                "Its folder is no longer there. Its tabs keep running until you forget it."
            )
        }
    }

    /// The detail of a restart, such as `2 sessions ended at 03:12. Resume them from their panes or Sessions.`.
    package static func ended(_ sessions: Int, at: String) -> String {
        sessions == 1
            ? "1 session ended at \(at). Resume it from its pane or Sessions."
            : "\(sessions) sessions ended at \(at). Resume them from their panes or Sessions."
    }

    /// The detail of an expired sign-in, such as `The sign-in expired. ring-buffer and 1 more agent wait.`.
    ///
    /// With no agent open here: `The sign-in expired. Its agents wait.`
    package static func waiting(_ agents: [String]) -> String {
        guard let first = agents.first else { return "The sign-in expired. Its agents wait." }
        let more = agents.count - 1
        switch more {
        case 0: return "The sign-in expired. \(first)'s agent waits."
        case 1: return "The sign-in expired. \(first) and 1 more agent wait."
        default: return "The sign-in expired. \(first) and \(more) more agents wait."
        }
    }
}

/// A workspace that went to another machine: what the notice of its move tells.
package struct MovedWorkspace: Sendable, Hashable {
    /// The workspace's name.
    package var workspace: String
    /// The machine it went to, as the user names it.
    package var machine: String
    /// How many agent tabs opened again there.
    package var agentTabs: Int
    /// The setup that ran there after the move; `nil` when none ran through.
    package var setup: String?

    package var from: String
    package var agentsLeft: [AgentKind]

    package init(
        workspace: String,
        machine: String,
        agentTabs: Int,
        setup: String?,
        from: String = "",
        agentsLeft: [AgentKind] = []
    ) {
        self.workspace = workspace
        self.machine = machine
        self.agentTabs = agentTabs
        self.setup = setup
        self.from = from
        self.agentsLeft = agentsLeft
    }

    package static func conversationsStayed(of agent: AgentKind, on machine: String) -> String {
        "\(agent.productName) conversations stayed on \(machine): \(agent.productName) isn't installed there."
    }

    /// `2 agent tabs reopened there; each continues its conversation with your next message. Setup ran: uv sync.`;
    /// `nil` with neither.
    package var detail: String? {
        var parts: [String] = []
        if agentTabs > 0 {
            parts.append(
                "\(plural(agentTabs, "agent tab")) reopened there; each continues its "
                    + "conversation with your next message."
            )
        }
        parts += agentsLeft.map { Self.conversationsStayed(of: $0, on: from) }
        if let setup { parts.append("Setup ran: \(setup).") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Something on a machine that waits for the user while its agents work, as the bell's yellow row tells it.
package struct MachineConcern: Sendable, Hashable {
    /// What fixes it.
    package enum Fix: Sendable, Hashable {
        /// Sign in to the agent there again.
        case signIn(AgentKind)
        /// The machine's key for the git hostings.
        case gitAccess
        /// Settings › Machines on the machine.
        case settings
    }

    package var machine: String
    /// `Claude sign-in on dev-3 expires in 3 days`.
    package var title: String
    /// `dev-3 · setup-token, until 11 Nov`.
    package var text: String
    /// The link's words, such as `Sign in again…`.
    package var link: String
    package var fix: Fix

    package init(machine: String, title: String, text: String, link: String, fix: Fix) {
        self.machine = machine
        self.title = title
        self.text = text
        self.link = link
        self.fix = fix
    }
}

/// What the servers did while this Mac was off or asleep, told once when Drakkar connects again: one row in the
/// bell and one notice, in the window's stack or as a macOS banner, not a notice per event.
package struct AwaySummary: Hashable, Sendable {
    /// When this Mac went away, as the user reads it: `23:40`.
    package var since: String
    /// The notifications the servers would have shown meanwhile.
    package var events: Int
    /// The agents that wait for an answer now.
    package var waiting: Int
    /// The servers they come from.
    package var machines: [String]

    package init(since: String, events: Int, waiting: Int, machines: [String]) {
        self.since = since
        self.events = events
        self.waiting = waiting
        self.machines = machines
    }

    /// The switches in Settings › Notifications it goes by: an agent that waits for an answer makes it one that needs
    /// the user, else it tells what the agents did, as their finishes do.
    package var category: NoticeCategory {
        waiting > 0 ? .needsYou : .finished
    }

    /// The row's title: `While this Mac was away`.
    package var title: String { "While this Mac was away" }

    /// `12 events on dev-1, dev-2 since 23:40 · 2 agents wait for an answer`.
    package var text: String {
        var text = "\(plural(events, "event")) on \(machines.joined(separator: ", ")) since \(since)"
        if waiting > 0 { text += " · \(plural(waiting, "agent")) \(waiting == 1 ? "waits" : "wait") for an answer" }
        return text
    }

    /// The words of the one macOS banner for all of them.
    package var systemNotification: (title: String, body: String) {
        let body =
            "\(plural(events, "event")) on your servers"
            + (waiting > 0
                ? "; \(plural(waiting, "agent")) \(waiting == 1 ? "waits" : "wait") for an answer." : ".")
        return (title, body)
    }
}
