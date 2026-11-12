import Foundation
import Observation

/// What the servers did while this Mac was off or asleep, told once when Drakkar connects again: one row in the
/// bell and one macOS notification, not a notice per event.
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

    /// The row's title: `While this Mac was away`.
    package var title: String { "While this Mac was away" }

    /// `12 events on dev-1, dev-2 since 23:40 · 2 agents wait for an answer`.
    package var text: String {
        var text = "\(Self.count(events, "event")) on \(machines.joined(separator: ", ")) since \(since)"
        if waiting > 0 { text += " · \(Self.count(waiting, "agent")) \(waiting == 1 ? "waits" : "wait") for an answer" }
        return text
    }

    /// The one macOS notification for all of them.
    package var systemNotification: (title: String, body: String) {
        let body =
            "\(Self.count(events, "event")) on your servers"
            + (waiting > 0
                ? "; \(Self.count(waiting, "agent")) \(waiting == 1 ? "waits" : "wait") for an answer." : ".")
        return (title, body)
    }

    private static func count(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }
}

/// The machines in the bell: their problems in the history and the summary of what happened without this Mac.
///
/// A failed machine (the Claude sign-in expired) is a pinned problem: it turns the bell red until it is solved. A
/// machine that needs attention (a setup-token running out, no git access) is a plain row.
@Observable
@MainActor
package final class MachineBell {
    package let machines: MachinesModel
    /// What happened without this Mac, until the history is opened.
    package var away: AwaySummary?
    /// The summary was seen: it stays as a row, it no longer counts on the bell.
    package private(set) var awaySeen = false

    package init(machines: MachinesModel) {
        self.machines = machines
    }

    /// A row the bell shows for a machine.
    package struct Row: Hashable, Sendable {
        package enum Kind: Hashable, Sendable {
            /// Red, pinned on top: the machine's agents do not work.
            case problem
            /// Yellow: agents work, something waits for the user.
            case attention
        }

        package var machine: String
        package var kind: Kind
        package var title: String
        package var text: String
        /// The link that solves it: `Sign in again…`, `Set up git access…`.
        package var link: String
        /// What the link asks of the machine; `nil` opens Settings › Machines on it.
        package var request: MachineAction?
    }

    /// The servers' problems: failed ones first.
    package var rows: [Row] {
        let rows: [Row] = machines.servers.compactMap { server in
            switch server.health {
            case .failed(let failure): Self.row(server.name, failure)
            // A machine without a sandbox tells it on its panel and over its automations, not in the bell.
            case .attention(.noSandbox): nil
            case .attention(let attention): Self.row(server.name, attention)
            case .online, .connecting, .offline, .updating: nil
            }
        }
        return rows.filter { $0.kind == .problem } + rows.filter { $0.kind == .attention }
    }

    private static func row(_ name: String, _ failure: MachineFailure) -> Row {
        switch failure {
        case .signInExpired:
            Row(
                machine: name,
                kind: .problem,
                title: "Claude sign-in expired on \(name)",
                text: "\(name) · Agents and automations there wait.",
                link: "Sign in again…",
                request: .signIn(name)
            )
        case .host(let reason):
            Row(
                machine: name,
                kind: .problem,
                title: "\(name): \(reason)",
                text: "\(name) · Agents there don't work.",
                link: "Open Settings › Machines"
            )
        }
    }

    private static func row(_ name: String, _ attention: MachineAttention) -> Row {
        switch attention {
        case .noGitAccess:
            Row(
                machine: name,
                kind: .attention,
                title: "No git access on \(name)",
                text: "\(name) · \(attention.word)",
                link: "Set up git access…",
                request: .showKey(name)
            )
        case .signInExpiring(let days, let method):
            Row(
                machine: name,
                kind: .attention,
                title: "Claude sign-in on \(name) expires in \(days) day\(days == 1 ? "" : "s")",
                text: "\(name) · \(method == .token ? "setup-token" : method.title)",
                link: "Sign in again…",
                request: .signIn(name)
            )
        case .lowDisk, .setupUnfinished, .noSandbox:
            Row(
                machine: name,
                kind: .attention,
                title: "\(name): \(attention.word)",
                text: name,
                link: "Open Settings › Machines"
            )
        }
    }

    /// True while a machine's agents do not work: the bell is red.
    package var hasProblem: Bool { rows.contains { $0.kind == .problem } }

    /// What the bell's count adds: the summary until it is seen.
    package var missed: Int { away != nil && !awaySeen ? 1 : 0 }

    /// The history opened: the summary was seen.
    package func opened() {
        awaySeen = true
    }

    /// The servers told what happened without this Mac: one row, and the notification the connection posts.
    package func cameBack(_ summary: AwaySummary) {
        away = summary
        awaySeen = false
    }

    /// What the link of a row asks of its machine; `nil` opens Settings › Machines on it.
    package func request(of row: Row) -> MachineAction? {
        row.request
    }

    /// The tooltip words of the bell's red problems.
    package var problemTitles: [String] {
        rows.filter { $0.kind == .problem }.map(\.title)
    }
}
