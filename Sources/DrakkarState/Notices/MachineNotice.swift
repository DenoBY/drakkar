import Foundation

/// News of a machine the window tells: a workspace moved there, its host started anew under open sessions, Claude's
/// sign-in there expired, something there that waits for the user while its agents work.
package enum MachineNotice: Sendable, Hashable {
    /// A workspace went to another machine with its tabs.
    case moved(MovedWorkspace)
    /// The host of `machine` started anew, as after the machine restarted: the sessions of `sessions` panes ended at
    /// `at`, as the user reads it, such as `03:12`.
    case restarted(machine: String, sessions: Int, at: String)
    /// Claude's sign-in on `machine` expired: the agents of the workspaces named wait, the first one or two by name.
    case signInExpired(machine: String, agents: [String])
    /// Something on `machine` waits for the user while its agents work, such as a setup-token close to its end.
    case attention(MachineConcern)

    /// True for a workspace's move: good news, the rest wait for the user.
    package var isMoved: Bool {
        if case .moved = self { true } else { false }
    }

    /// What it tells in words, for a macOS banner and the history: its title and a detail.
    package var words: (title: String, detail: String?) {
        switch self {
        case .moved(let moved): ("\(moved.workspace) moved to \(moved.machine)", moved.detail)
        case .restarted(let machine, let sessions, let at): ("\(machine) restarted", Self.ended(sessions, at: at))
        case .signInExpired(let machine, let agents):
            ("Sign in to Claude on \(machine)", Self.waiting(agents))
        case .attention(let concern): (concern.title, concern.text)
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
    /// How many Claude tabs opened again there.
    package var claudeTabs: Int
    /// The setup that ran there after the move; `nil` when none ran through.
    package var setup: String?

    package init(workspace: String, machine: String, claudeTabs: Int, setup: String?) {
        self.workspace = workspace
        self.machine = machine
        self.claudeTabs = claudeTabs
        self.setup = setup
    }

    /// `2 Claude tabs reopened there; each continues its conversation with your next message. Setup ran: uv sync.`;
    /// `nil` with neither.
    package var detail: String? {
        var parts: [String] = []
        if claudeTabs > 0 {
            // The words of the sheet's own end.
            parts.append(
                "\(claudeTabs) Claude tab\(claudeTabs == 1 ? "" : "s") reopened there; each continues its "
                    + "conversation with your next message."
            )
        }
        if let setup { parts.append("Setup ran: \(setup).") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Something on a machine that waits for the user while its agents work, as the bell's yellow row tells it.
package struct MachineConcern: Sendable, Hashable {
    /// What fixes it.
    package enum Fix: Sendable, Hashable {
        /// Sign in to Claude there again.
        case signIn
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
