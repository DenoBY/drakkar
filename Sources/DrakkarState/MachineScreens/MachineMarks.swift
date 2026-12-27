import DrakkarModel
import Foundation
import Observation

/// Something a mixed list shows that lives on one machine.
package enum MarkedThing: Hashable, Sendable {
    /// A workspace, by its path on its machine.
    case workspace(String)
    /// The copy the branch button of a project shows, by the project's root on this Mac.
    case branch(String)
    /// A Claude session, by its id.
    case session(String)
    /// An Inbox item, by its id.
    case inboxItem(String)
    /// An automation, by its id.
    case automation(String)
    /// A Backlog task, by its project's root and number (``backlogTask(_:root:)``): the machine of its workspace or
    /// agent.
    case task(String)
    /// A Scratch session, by its id.
    case scratchSession(String)
}

extension MarkedThing {
    /// The task `number` of the backlog of the project at the normalized `root`: each project numbers its own.
    package static func backlogTask(_ number: Int, root: String) -> MarkedThing {
        .task("\(root)#\(number)")
    }
}

/// How a pane reaches its agent on a server, when not plainly: the strip under its terminal, the word in its tab
/// and the sidebar, the status bar.
package enum PaneLink: Hashable, Sendable {
    /// The connection dropped and Drakkar connects again; the agent keeps working there.
    case reconnecting
    /// The machine is offline since a time as the user reads it; the agent keeps running there.
    case detached(since: String)
    /// `drakkar-host` there is being replaced; the agent keeps running.
    case updating
    /// The machine restarted at a time and the session ended: Resume or Open shell here.
    case lost(at: String)
    /// The sign-in of these agents there expired: they wait, the others go on.
    case signInExpired([AgentKind])
    case serverIsNewer(NewerServer)

    /// How a pane that runs `kind` is reached: another agent's expired sign-in is not its business, nor any a shell's.
    package func of(_ kind: AgentKind?) -> PaneLink? {
        guard case .signInExpired(let agents) = self else { return self }
        guard let kind, agents.contains(kind) else { return nil }
        return .signInExpired([kind])
    }

    /// True when nothing is to be done: the strip is grey, without buttons, and goes by itself.
    package var isQuiet: Bool {
        switch self {
        case .reconnecting, .detached, .updating: true
        case .lost, .signInExpired, .serverIsNewer: false
        }
    }

    /// The word of the tab and the pane's state, such as `reconnecting`.
    package var word: String {
        switch self {
        case .reconnecting: "reconnecting"
        case .detached: "detached"
        case .updating: "updating"
        case .lost: "lost"
        case .signInExpired: "sign-in expired"
        case .serverIsNewer: "update Drakkar"
        }
    }

    /// The strip's sentence on `machine`, and the muted one after it, about the pane's agent or, under a shell pane,
    /// its shell.
    package func strip(on machine: String, isAgent: Bool = true) -> (title: String, note: String) {
        switch self {
        case .reconnecting:
            (
                "Reconnecting to \(machine)…",
                isAgent ? "The agent keeps working there." : "The shell keeps running there."
            )
        case .detached(let since):
            (
                "Detached: \(machine) is offline since \(since).",
                "The \(isAgent ? "agent" : "shell") keeps running there; the pane catches up when it's back."
            )
        case .updating: ("Updating Drakkar on \(machine).", "The \(isAgent ? "agent" : "shell") keeps running.")
        case .lost(let at): ("\(machine) restarted at \(at).", "Its last output is above.")
        case .signInExpired(let agents):
            (
                "\(agents.displayNames)'s sign-in on \(machine) expired.",
                "The agent waits; nothing is lost."
            )
        case .serverIsNewer(let newer):
            ("\(machine) runs Drakkar \(newer.server).", "This Mac has \(newer.mac). \(NewerServer.advice)")
        }
    }

    /// What the workspace's row says under its name, given what its agent did: `working · reconnecting`,
    /// `was working`, `session lost`.
    package func rowNote(after status: String) -> String {
        switch self {
        case .reconnecting: "\(status) · reconnecting"
        case .detached: "was \(status)"
        case .updating: status
        case .lost: "session lost"
        case .signInExpired: "sign-in expired"
        case .serverIsNewer: "update Drakkar"
        }
    }
}

/// A move of a workspace under way, as its sidebar row says it: `moving to dev-1 · 62%`.
package struct MoveMark: Hashable, Sendable {
    package var target: String
    /// The share sent, `nil` while a step without bytes runs.
    package var share: Double?
    /// The connection dropped: the move waits for the machine.
    package var isWaiting: Bool

    package init(target: String, share: Double? = nil, isWaiting: Bool = false) {
        self.target = target
        self.share = share
        self.isWaiting = isWaiting
    }

    /// `moving to dev-1 · 62%`, `moving to dev-1 · waiting for dev-1`.
    package var note: String {
        if isWaiting { return "moving to \(target) · waiting for \(target)" }
        guard let share else { return "moving to \(target)…" }
        return "moving to \(target) · \(Int((share * 100).rounded()))%"
    }
}

/// A machine problem shown once above a list of its things: the offline machine with why and Reconnect, the user's
/// attempt under way, the expired sign-in with Sign in….
package struct MachineProblem: Hashable, Sendable {
    package enum Kind: Hashable, Sendable {
        case offline
        /// The user's Reconnect is under way: a spinner, no link.
        case reconnecting
        case signInExpired(AgentKind)
    }

    package var machine: String
    package var kind: Kind
    package var text: String
    /// How the attempts to reach the machine go, for the lines under the text.
    package var retry: MachineRetry?

    package init(machine: String, kind: Kind, text: String, retry: MachineRetry? = nil) {
        self.machine = machine
        self.kind = kind
        self.text = text
        self.retry = retry
    }

    /// Whether the machine does not answer: offline, or the user's attempt is under way.
    package var isOffline: Bool {
        if case .signInExpired = kind { false } else { true }
    }

    /// The link's title: `Reconnect`, `Sign in…`; `nil` while the user's attempt is under way.
    package var action: String? {
        switch kind {
        case .offline: "Reconnect"
        case .reconnecting: nil
        case .signInExpired: "Sign in…"
        }
    }

    /// What the link asks of the machine.
    package var request: MachineAction {
        if case .signInExpired(let agent) = kind { .signIn(machine, agent) } else { .reconnect(machine) }
    }

    /// The muted lines under the text, one per line: the reason and the time line, or what the user's attempt waits
    /// for.
    ///
    /// - Parameter now: The moment the countdown counts from.
    /// - Returns: The lines; none when there is nothing to tell.
    package func detail(now: Date) -> [String] {
        guard let retry else { return [] }
        if kind == .reconnecting {
            return ["Waiting for \(retry.host), up to \(retry.waitSeconds) s"]
        }
        return [retry.reason, retry.timeLine(now: now)].compactMap(\.self)
    }
}

/// What lives on which machine in the project window's mixed lists, and how each machine is reached: the labels
/// after names, the machine filters, the offline and lost states.
///
/// The connection fills it from the machines' hosts; without it, or without a server, nothing shows a machine.
@Observable
@MainActor
package final class MachineMarks {
    package let machines: MachinesModel
    /// The machine of each thing a list shows, by its name; things of this Mac need no entry.
    package var places: [MarkedThing: String] = [:]
    /// How the panes of each server reach what runs there, by the server's name; a server reached plainly has no
    /// entry.
    package var links: [String: PaneLink] = [:]
    /// The machines whose things are still on their way, by the list that shows them: `Loading dev-1's items…`.
    package var loading: [MachineFilterKey: Set<String>] = [:]
    /// The servers' places whose sessions are still on their way, by their ``MarkedThing/branch(_:)``: each project
    /// lists its own.
    package var loadingSessions: Set<MarkedThing> = []
    /// Workspaces moving to another machine, by path.
    package var moves: [String: MoveMark] = [:]
    /// The machine each list is filtered by, by name; a list without one shows every machine.
    package var filters: [MachineFilterKey: String] = [:]

    package init(machines: MachinesModel) {
        self.machines = machines
    }

    /// The server named `old` is named `new` now: what lives there, the lists filtered by it and those it still sends
    /// go by the new name at once, not after the labels are next gathered.
    package func renamed(_ old: String, to new: String) {
        for (thing, name) in places where name == old { places[thing] = new }
        for (key, name) in filters where name == old { filters[key] = new }
        if let link = links.removeValue(forKey: old) { links[new] = link }
        for (key, names) in loading where names.contains(old) {
            loading[key] = names.subtracting([old]).union([new])
        }
    }

    /// The server `thing` lives on: `nil` for this Mac's things and while there is no server, as then no label
    /// shows.
    package func machine(of thing: MarkedThing) -> MachineSummary? {
        guard machines.hasServers, let name = places[thing], name != machines.thisMac.name else { return nil }
        return machines.machine(named: name)
    }

    /// The name of the machine `thing` lives on, this Mac's included.
    package func machineName(of thing: MarkedThing) -> String {
        machine(of: thing)?.name ?? machines.thisMac.name
    }

    /// True when `thing` lives on a machine that does not answer: its rows are grey and read-only.
    package func isOffline(_ thing: MarkedThing) -> Bool {
        machine(of: thing).map { !$0.health.isReachable } ?? false
    }

    /// The server of the place whose checkout is at `root` while it does not answer: its name and since when; `nil`
    /// while it answers, and for this Mac's.
    package func offline(place root: String) -> OfflineMachine? {
        guard let machine = machine(of: .branch(root)), case .offline(let since) = machine.health else { return nil }
        return OfflineMachine(
            name: machine.name,
            since: since,
            reason: machine.retry?.reason,
            isReconnecting: machine.retry?.attempt == .user
        )
    }

    /// The servers of the places at `roots` whose sessions are still on their way, by name: `Loading sessions from
    /// dev-1…`.
    package func sessionsLoading(atPlaces roots: [String]) -> Set<String> {
        Set(
            roots.compactMap { root in
                loadingSessions.contains(.branch(root)) ? machine(of: .branch(root))?.name : nil
            }
        )
    }

    /// The server of the copy at `path` of the place whose checkout is at `root`: the machine its workspace is marked
    /// on, else the place's server when the place is on one (`onServer`), as a server's place keeps its main checkout,
    /// agents' copies and external worktrees there too; `nil` for this Mac's.
    package func machine(ofCopy path: String, place root: String, onServer: Bool) -> MachineSummary? {
        if let marked = machine(of: .workspace(path)) { return marked }
        return onServer ? machine(of: .branch(root)) : nil
    }

    /// How the panes of the copy at `path` of the place at `root` reach their server, one rule for every pane there:
    /// `nil` when plainly, and on this Mac.
    package func link(ofCopy path: String, place root: String, onServer: Bool, running kind: AgentKind?) -> PaneLink? {
        machine(ofCopy: path, place: root, onServer: onServer).flatMap { links[$0.name]?.of(kind) }
    }

    /// The problems of the machines of `things`, once each: offline machines first, then expired sign-ins.
    package func banners(for things: [MarkedThing]) -> [MachineProblem] {
        var seen = Set<String>()
        var offline: [MachineProblem] = []
        var signIn: [MachineProblem] = []
        for machine in things.compactMap(machine(of:)) where seen.insert(machine.name).inserted {
            switch machine.health {
            case .offline(let since):
                let reconnecting = machine.retry?.attempt == .user
                offline.append(
                    MachineProblem(
                        machine: machine.name,
                        kind: reconnecting ? .reconnecting : .offline,
                        text: reconnecting
                            ? "Reconnecting to \(machine.name)…" : "No connection to \(machine.name) since \(since)",
                        retry: machine.retry
                    )
                )
            case .failed(.signInExpired(let agents)), .attention(.signInExpired(let agents)):
                guard let first = agents.first else { break }
                signIn.append(
                    MachineProblem(
                        machine: machine.name,
                        kind: .signInExpired(first),
                        text: "\(agents.displayNames)'s sign-in on \(machine.name) expired; its agents wait."
                    )
                )
            default: break
            }
        }
        return offline + signIn
    }

    /// The machines of a filter over `things`, with how many of them each holds: every machine that holds one,
    /// this Mac first; empty while all of them live on one machine, as then the filter does not show.
    package func filterChoices(for things: [MarkedThing]) -> [MachineFilterChoice] {
        var counts: [String: Int] = [:]
        for thing in things { counts[machineName(of: thing), default: 0] += 1 }
        guard counts.count > 1 else { return [] }
        return machines.all.compactMap { machine in
            counts[machine.name].map { MachineFilterChoice(machine: machine, count: $0) }
        }
    }

    /// True when `thing` passes the machine filter `name`; `nil` passes everything.
    package func passes(_ thing: MarkedThing, filter name: String?) -> Bool {
        guard let name else { return true }
        return machineName(of: thing) == name
    }
}

/// A server that does not answer, as the strips over its things say it: `No connection to dev-1 since 14:20`.
package struct OfflineMachine: Hashable, Sendable {
    package var name: String
    /// Since when, as the user reads it: `14:20`.
    package var since: String
    /// Why the last attempt failed, in plain words; `nil` before one told why.
    package var reason: String?
    /// Whether the user's Reconnect is under way.
    package var isReconnecting: Bool

    package init(name: String, since: String, reason: String? = nil, isReconnecting: Bool = false) {
        self.name = name
        self.since = since
        self.reason = reason
        self.isReconnecting = isReconnecting
    }

    /// The strip's first sentence: `No connection to dev-1 since 14:20. dev-1 doesn't answer.`, or
    /// `Reconnecting to dev-1…` while the user's attempt runs.
    package var lead: String {
        if isReconnecting { return "Reconnecting to \(name)…" }
        return "No connection to \(name) since \(since)." + (reason.map { " \($0)." } ?? "")
    }

    /// Why what changes the place's files waits, as greyed controls tell it: `dev-1 is offline since 14:20`.
    package var refusal: String {
        "\(name) is offline since \(since)"
    }
}

/// A list with a Machine filter.
package enum MachineFilterKey: Hashable, Sendable {
    case sessions
    case inbox
}

/// A machine of a filter menu: `dev-1  7`, `home-server  3 · offline`.
package struct MachineFilterChoice: Hashable, Sendable {
    package var machine: MachineSummary
    package var count: Int

    /// The count and, for a machine that does not answer, ` · offline`.
    package var detail: String {
        machine.health.isReachable ? "\(count)" : "\(count) · offline"
    }
}
