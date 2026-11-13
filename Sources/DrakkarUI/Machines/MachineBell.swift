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
/// machine that needs attention (a setup-token running out, no git access) is a row under APP with the time it began,
/// counted on the bell until the history is opened. Each row is told once in the stack as it begins
/// (``onRowBegan``).
@Observable
@MainActor
package final class MachineBell {
    package let machines: MachinesModel
    /// What happened without this Mac, until the history is opened.
    package var away: AwaySummary?
    /// The summary was seen: it stays as a row, it no longer counts on the bell.
    package private(set) var awaySeen = false
    /// When each row began as this run saw it, by its key.
    package private(set) var began: [String: Date] = [:]
    /// The yellow rows seen in the history since they began, by key: they no longer count on the bell.
    private var seenRows: Set<String> = []
    /// Tells a row that began in the stack; the notice's id comes back, to take it back once the row goes.
    @ObservationIgnored package var onRowBegan: ((Row) -> UUID?)?
    /// Takes back the notice of a row that went.
    @ObservationIgnored package var onRowGone: ((UUID) -> Void)?
    /// The notices told of the rows standing, by key.
    @ObservationIgnored private var told: [String: UUID] = [:]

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
        /// Stands for the row while the machine has the same trouble: its machine and what is wrong there.
        package var key: String
        /// Whether it is news the stack tells as it begins: a setup the user closed unfinished is not.
        package var isNews = true
    }

    /// The servers' problems: failed ones first.
    package var rows: [Row] {
        let rows: [Row] = machines.servers.compactMap { server in
            let detail = machines.details[server.name]
            switch server.health {
            case .failed(let failure): return Self.row(server.name, failure)
            // A machine without a sandbox tells it on its panel and over its automations, not in the bell.
            case .attention(.noSandbox): return nil
            case .attention(let attention): return Self.row(server.name, attention, detail: detail)
            case .online, .connecting, .offline, .updating: return nil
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
                request: .signIn(name),
                key: "\(name):signIn"
            )
        case .host(let reason):
            Row(
                machine: name,
                kind: .problem,
                title: "\(name): \(reason)",
                text: "\(name) · Agents there don't work.",
                link: "Open Settings › Machines",
                key: "\(name):host"
            )
        }
    }

    private static func row(_ name: String, _ attention: MachineAttention, detail: MachineDetail?) -> Row {
        switch attention {
        case .noGitAccess:
            // The hostings its git is refused by, as Check access or the look at the places' origins found.
            let refused =
                detail?.git?.hostings.compactMap { hosting -> String? in
                    if case .denied = hosting.access { hosting.host } else { nil }
                } ?? []
            let origin = detail?.git?.unreachableOrigin.map { [$0] } ?? []
            let what = (refused.isEmpty ? origin : refused).joined(separator: ", ")
            return Row(
                machine: name,
                kind: .attention,
                title: "No git access on \(name)",
                text: "\(name) · " + (what.isEmpty ? "push and clone fail" : "\(what): push and clone fail"),
                link: "Set up git access…",
                request: .showKey(name),
                key: "\(name):git"
            )
        case .signInExpiring(let days, let method):
            let until = detail?.signIn?.until.map { ", until \($0)" } ?? ""
            return Row(
                machine: name,
                kind: .attention,
                title: "Claude sign-in on \(name) expires in \(days) day\(days == 1 ? "" : "s")",
                text: "\(name) · \(method == .token ? "setup-token" : method.title)\(until)",
                link: "Sign in again…",
                request: .signIn(name),
                key: "\(name):expiring"
            )
        case .lowDisk, .setupUnfinished, .noSandbox:
            return Row(
                machine: name,
                kind: .attention,
                title: "\(name): \(attention.word)",
                text: name,
                link: "Open Settings › Machines",
                key: "\(name):\(attention.word)",
                isNews: attention != .setupUnfinished
            )
        }
    }

    /// True while a machine's agents do not work: the bell is red.
    package var hasProblem: Bool { rows.contains { $0.kind == .problem } }

    /// What the bell's count adds: the summary and the yellow rows until the history shows them.
    package var missed: Int {
        let unseen = rows.filter { $0.kind == .attention && !seenRows.contains($0.key) }.count
        return (away != nil && !awaySeen ? 1 : 0) + unseen
    }

    /// The history opened: the summary and the yellow rows standing were seen.
    package func opened() {
        awaySeen = true
        seenRows.formUnion(rows.filter { $0.kind == .attention }.map(\.key))
    }

    /// Notes the rows that began and went since the last look.
    ///
    /// One that began gets its time and is told in the stack once, one that went has its notice taken back. The
    /// machines' owner calls it whenever their health changes.
    ///
    /// - Parameter now: When it looks.
    package func noteRows(now: Date = Date()) {
        let standing = rows
        let keys = Set(standing.map(\.key))
        // A machine out of touch for a while tells nothing of its troubles: they are not gone, nor new once it is back.
        let quiet = Set(machines.servers.filter { !Self.tells($0.health) }.map { "\($0.name):" })
        for key in began.keys where !keys.contains(key) && !quiet.contains(where: key.hasPrefix) {
            began[key] = nil
            seenRows.remove(key)
            if let id = told.removeValue(forKey: key) { onRowGone?(id) }
        }
        for row in standing where began[row.key] == nil {
            began[row.key] = now
            if row.isNews, let id = onRowBegan?(row) { told[row.key] = id }
        }
    }

    /// The server named `old` is named `new` now: its rows keep when they began and whether they were seen, and the
    /// notice told of each, which names the old name, is taken back without being told again.
    package func renamed(_ old: String, to new: String) {
        let prefix = "\(old):"
        func renamedKey(_ key: String) -> String {
            key.hasPrefix(prefix) ? "\(new):" + key.dropFirst(prefix.count) : key
        }
        began = Dictionary(began.map { (renamedKey($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        seenRows = Set(seenRows.map(renamedKey))
        for (key, id) in told where key.hasPrefix(prefix) {
            told[key] = nil
            onRowGone?(id)
        }
        if let away, away.machines.contains(old) {
            self.away?.machines = away.machines.map { $0 == old ? new : $0 }
        }
    }

    /// Whether a machine of `health` tells its troubles now: it answers and is not being updated.
    private static func tells(_ health: MachineHealth) -> Bool {
        switch health {
        case .online, .attention, .failed: true
        case .connecting, .offline, .updating: false
        }
    }

    /// Sets when the row `key` began, for a sample of the bell.
    package func noteBegan(_ key: String, at date: Date) {
        began[key] = date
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
