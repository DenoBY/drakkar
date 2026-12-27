import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// How a machine is doing, as its label, its dot and its status word show it.
package enum MachineHealth: Hashable, Sendable {
    case online
    /// Connecting, or connecting again after the connection dropped.
    case connecting
    /// No connection since a time as the user reads it, such as `14:02`.
    case offline(since: String)
    /// `drakkar-host` is being replaced by a newer build; agents keep running.
    case updating
    /// Agents there work, but something needs the user.
    case attention(MachineAttention)
    /// Agents there do not work.
    case failed(MachineFailure)

    /// The colour family of the machine's label.
    package var tone: MachineTone {
        switch self {
        // Its agents work but those of one: the panel says whose, the machine is well.
        case .online, .connecting, .updating, .attention(.signInExpired): .normal
        case .offline: .offline
        case .attention: .attention
        case .failed: .error
        }
    }

    /// The status as words, such as `online` or `offline since 14:02`.
    package var word: String {
        switch self {
        case .online: "online"
        case .connecting: "connecting"
        case .offline(let since): "offline since \(since)"
        case .updating: "updating"
        case .attention(let attention): attention.word
        case .failed(let failure): failure.word
        }
    }

    /// Whether the machine answers: its data can be changed and new work started on it.
    package var isReachable: Bool {
        switch self {
        case .offline, .failed(.serverIsNewer): false
        case .online, .connecting, .updating, .attention, .failed: true
        }
    }

    /// Whether a workspace can move there: a host of another build takes nothing until Drakkar updated it.
    package var takesWorkspaces: Bool {
        switch self {
        case .online, .connecting, .attention, .failed(.signInExpired): true
        case .offline, .updating, .failed(.host), .failed(.reinstalled), .failed(.serverIsNewer): false
        }
    }

    /// Whether its host is connected now: what goes through it, such as the links and switches of its panel, works.
    package var isConnected: Bool {
        switch self {
        case .online, .attention, .failed(.signInExpired): true
        case .connecting, .offline, .updating, .failed(.host), .failed(.reinstalled), .failed(.serverIsNewer): false
        }
    }
}

extension MachineHealth {
    /// The agents there whose sign-in expired, all of them or some.
    package var signedOut: [AgentKind] {
        switch self {
        case .failed(.signInExpired(let agents)), .attention(.signInExpired(let agents)): agents
        case .online, .connecting, .offline, .updating, .attention, .failed: []
        }
    }
}

/// What needs the user on a machine whose agents work.
package enum MachineAttention: Hashable, Sendable {
    /// The sign-in of these agents there expired or is gone; those of the others work.
    case signInExpired([AgentKind])
    /// The sign-in of an agent there runs out in `days` days.
    case signInExpiring(AgentKind, days: Int, method: AgentSignInMethod)
    /// The server's git does not reach a project's origin: agents work, push and clone do not.
    case noGitAccess
    /// The server's disk is nearly full.
    case lowDisk
    /// The setup was closed before its end.
    case setupUnfinished
    /// Automations' commands can't run in a sandbox there, for this reason: agents work.
    case noSandbox(reason: String)

    /// The reason in a few words, such as `setup-token expires in 3 days`.
    package var word: String {
        switch self {
        case .signInExpired: "online"
        case .signInExpiring(_, let days, let method):
            "\(method == .token ? "setup-token" : "sign-in") expires in \(plural(days, "day"))"
        case .noGitAccess: "no git access"
        case .lowDisk: "low on disk space"
        case .setupUnfinished: "setup not finished"
        case .noSandbox(let reason): "Sandbox for commands: \(reason)"
        }
    }
}

/// Why a machine's agents do not work.
package enum MachineFailure: Hashable, Sendable {
    /// The sign-in of every agent there, these, expired or is gone.
    case signInExpired([AgentKind])
    /// `drakkar-host` there does not work: it refused, or it could not be installed.
    case host(MachineHostProblem)
    /// Another `drakkar-host` answers at the address, reached with the machine's own ssh access: Drakkar was
    /// installed there again; Use this server takes it.
    case reinstalled
    case serverIsNewer(NewerServer)

    /// The reason in a few words, such as `sign-in expired`.
    package var word: String {
        switch self {
        case .signInExpired: "sign-in expired"
        case .host(let problem): problem.reason
        case .reinstalled: "new Drakkar install"
        case .serverIsNewer: "on a newer Drakkar"
        }
    }

    /// ``signInExpired`` in a title, such as `Claude sign-in expired on dev-1`.
    ///
    /// - Parameters:
    ///   - agents: Whose sign-in it is.
    ///   - end: The machine or the date it ends with; `nil` for none.
    /// - Returns: The title.
    package static func signInExpiredTitle(of agents: [AgentKind], on end: String? = nil) -> String {
        let title = "\(agents.displayNames) sign-in expired"
        return end.map { "\(title) on \($0)" } ?? title
    }
}

/// Why `drakkar-host` does not work on a machine, in words for its panel.
package struct MachineHostProblem: Hashable, Sendable {
    /// The reason in a few words, such as `The server lacks gzip.`: the machine's status word.
    package var reason: String
    /// What to do about it, such as `Install them on the server, then reconnect.`; `nil` when Reconnect is all.
    package var advice: String?
    /// What the server printed, for a failure that comes with it; the panel shows it in a block with Copy.
    package var output: String?

    package init(_ reason: String, advice: String? = nil, output: String? = nil) {
        self.reason = reason
        self.advice = advice
        self.output = output
    }
}

/// The colour family of a machine's label and status.
package enum MachineTone: Hashable, Sendable {
    /// The colour of the branch name in a solid frame.
    case normal
    /// Faint text in a dashed frame.
    case offline
    /// Yellow: agents work, something waits for the user.
    case attention
    /// Red: agents there do not work.
    case error
}

/// One machine of the machine list: this Mac or a server.
package struct MachineSummary: Identifiable, Hashable, Sendable {
    /// This Mac or a server.
    package enum Kind: Hashable, Sendable {
        case thisMac
        case server
    }

    /// The name the user knows the machine by, such as `dev-1`; `This Mac` for this Mac.
    package var name: String
    /// How it is reached, such as `deploy@10.0.4.12`; for this Mac, what it is, such as `MacBook Pro · always on`.
    package var address: String
    package var kind: Kind
    package var health: MachineHealth
    /// How the attempts to reach a server that does not answer go; `nil` for one that answers, or before an attempt
    /// told anything.
    package var retry: MachineRetry?

    package var id: String { name }

    package init(
        name: String,
        address: String,
        kind: Kind = .server,
        health: MachineHealth = .online,
        retry: MachineRetry? = nil
    ) {
        self.name = name
        self.address = address
        self.kind = kind
        self.health = health
        self.retry = retry
    }
}

/// The attempts to reach a server that does not answer, as its strip tells them: why the last one failed and when,
/// the countdown to the next, the one under way.
package struct MachineRetry: Hashable, Sendable {
    /// Who started the attempt under way.
    package enum Attempt: Hashable, Sendable {
        /// Drakkar on its own: the strip keeps its words and says `Trying now…`.
        case automatic
        /// The user, with Reconnect: the strip turns to `Reconnecting to dev-1…`.
        case user
    }

    /// Why the last attempt failed, in plain words: `203.0.113.148 doesn't answer`; `nil` before one told why.
    package var reason: String?
    /// When the last attempt failed, as the user reads it: `22:58`.
    package var triedAt: String?
    /// When the next attempt starts on its own; `nil` when none starts without the user.
    package var nextAt: Date?
    /// The attempt under way, `nil` between attempts.
    package var attempt: Attempt?
    /// Where the attempt goes, as `Waiting for 203.0.113.148` names it: the address without the user and the port.
    package var host: String
    /// How long an attempt waits for the server at most, in seconds.
    package var waitSeconds: Int

    package init(
        reason: String? = nil,
        triedAt: String? = nil,
        nextAt: Date? = nil,
        attempt: Attempt? = nil,
        host: String,
        waitSeconds: Int = 15
    ) {
        self.reason = reason
        self.triedAt = triedAt
        self.nextAt = nextAt
        self.attempt = attempt
        self.host = host
        self.waitSeconds = waitSeconds
    }

    /// The line under the reason: `Tried 22:58 · next try in 24 s`, `Trying now…`; `nil` when there is nothing to
    /// tell.
    ///
    /// - Parameter now: The moment the countdown counts from.
    /// - Returns: The line.
    package func timeLine(now: Date) -> String? {
        if attempt == .automatic { return "Trying now…" }
        guard let triedAt else { return nil }
        guard let nextAt else { return "Tried \(triedAt)" }
        let seconds = max(0, Int(nextAt.timeIntervalSince(now).rounded(.up)))
        return "Tried \(triedAt) · next try in \(seconds) s"
    }
}

/// A project that lives only on servers, as the menus name it.
package struct ServerOnlyProject: Hashable, Sendable {
    package var name: String
    /// The server of its root folder.
    package var machine: String

    package init(name: String, machine: String) {
        self.name = name
        self.machine = machine
    }
}

/// A project's folder on a server.
package struct MachinePlace: Hashable, Sendable {
    package var machine: MachineSummary
    /// The folder on that machine, with `~` for its home.
    package var path: String

    package init(machine: MachineSummary, path: String) {
        self.machine = machine
        self.path = path
    }
}

/// What the user asks of a machine from Welcome or Settings › Machines.
package enum MachineAction: Hashable, Sendable {
    /// Opens Connect a server.
    case connectServer
    case reconnect(String)
    case updateDrakkar
    /// The name typed over the server's on its page: it is checked again before it is taken.
    case rename(String, to: String)
    case restartHost(String)
    /// Opens the host's logs in a terminal on the machine.
    case logs(String)
    /// Change… of an agent's sign-in, Sign in again…, Replace token….
    case signIn(String, AgentKind)
    /// Picks up the setup where it was closed.
    case continueSetup(String)
    /// Shows the key the server reaches git hostings with.
    case showKey(String)
    case changeCommitIdentity(String)
    case addProject(String)
    case setSyncConnections(String, Bool)
    case setSyncInstructions(String, Bool)
    /// Retry of a sync of the connections that did not reach the machine.
    case retrySync(String)
    /// Fix on server… of a machine whose commands cannot run without a sandbox: the sudo sheet of the setup.
    case fixSandbox(String)
    /// Change… of the server's proxy: Settings › Proxy with the server picked.
    case changeProxy(String)
    /// Install… of an agent the server lacks, and Set up… of a pane that did not start for it: the setup at Install.
    case installAgent(String, AgentKind)
    case remove(String, RemoveMachineChoice)
    /// Remove machine… of a server's page: the sheet that asks what goes with it.
    case askToRemove(String)
    /// Use this server… of a server where Drakkar was installed again: the sheet that asks to take it.
    case askToUseServer(String)
    /// Use this server of that sheet: the server is the new install from now on, and its setup opens again.
    case useServer(String)
    /// Add <project> to <machine>… of the project rooted at `project` on this Mac.
    case addTo(project: URL, machine: String)
    /// Remove <project> from <machine>… of the project rooted at `project` on this Mac.
    case removeFrom(project: URL, machine: String)
}

/// Why Stop drakkar-host of Remove machine did not stop the host.
package enum HostStopFailure: Hashable, Sendable {
    /// The connection dropped before the host answered.
    case dropped
    /// The server did not come online within the wait, in seconds.
    case stayedOffline(seconds: Int)
    /// The host answered with an error, in its words.
    case refused(String)

    /// The reason after `Couldn't stop drakkar-host on <machine>: `, such as `the connection dropped`.
    package var words: String {
        switch self {
        case .dropped: "the connection dropped"
        case .stayedOffline(let seconds): "it stayed offline for \(seconds) s"
        case .refused(let words): words
        }
    }
}

/// Where Remove machine stands once the user agreed to stop the host.
package enum MachineRemoval: Hashable, Sendable {
    /// The host is being stopped: the sheet waits.
    case stopping
    /// The host did not stop: the machine stays, and the sheet offers Retry and Remove without stopping.
    case stopFailed(HostStopFailure)
}

/// What Remove machine also deletes on the server; the project folders always stay.
package struct RemoveMachineChoice: Hashable, Sendable {
    package var stopHost: Bool
    /// Deleting `~/.drakkar-host` needs the host stopped.
    package var deleteHostFolder: Bool

    package init(stopHost: Bool = false, deleteHostFolder: Bool = false) {
        self.stopHost = stopHost
        self.deleteHostFolder = deleteHostFolder && stopHost
    }
}

/// The last round trip to one server, observed apart from the other machines' values.
@Observable
@MainActor
private final class MachineRoundTrip {
    var value: RoundTrip?
}

/// Runs what the user asks of the machines: Connect a server…, Reconnect, Sign in again….
@MainActor
package protocol MachineActing: AnyObject {
    func perform(_ action: MachineAction)
}

/// The machines Welcome and Settings › Machines show, and what the user asks of them.
///
/// Without servers there are no machine labels anywhere: Welcome shows only Connect a server… and the projects
/// have no labels.
@Observable
@MainActor
package final class MachinesModel {
    package var thisMac: MachineSummary
    package var servers: [MachineSummary]
    /// The servers' folders of each project, by the project's root on this Mac.
    package var places: [URL: [MachinePlace]]
    /// What Settings › Machines shows of each machine, by name.
    package var details: [String: MachineDetail]
    /// The projects that live only on servers, by their root: their names and the server of the root, whose place
    /// the menus do not take away.
    package var serverOnly: [URL: ServerOnlyProject] = [:]
    /// The machine picked in Settings › Machines.
    package var selected: String?
    /// The machine whose projects Welcome lists; `nil` for every project.
    package var welcomeFilter: String?
    /// The server whose name Rename… of its row's menu asked to type over on its page.
    package var renameRequest: String?
    /// The machine whose Remove sheet is open in Settings › Machines.
    package var removing: String?
    /// How the removal of ``removing`` goes once its host is to stop; `nil` while the sheet asks.
    package var removal: MachineRemoval?
    /// What Remove machine has ticked: kept here, so a tick stays while its host stops.
    package private(set) var removeChoice = RemoveMachineChoice()
    /// The server whose Use this server sheet is open in Settings › Machines.
    package var usingServer: String?
    /// The last round trip to each server whose host answers, by name: one for all its panes.
    ///
    /// Each is observed on its own, so a heartbeat redraws only the numbers of its server, not the views around them.
    @ObservationIgnored private var roundTrips: [String: MachineRoundTrip] = [:]
    /// Runs what the user asks; nothing is run without one, as in a harness.
    @ObservationIgnored package weak var delegate: (any MachineActing)?

    package init(
        thisMac: MachineSummary,
        servers: [MachineSummary] = [],
        places: [URL: [MachinePlace]] = [:],
        details: [String: MachineDetail] = [:]
    ) {
        self.thisMac = thisMac
        self.servers = servers
        self.places = places
        self.details = details
    }

    /// Runs what the user asks.
    package func perform(_ action: MachineAction) {
        delegate?.perform(action)
    }

    /// This Mac, then the servers.
    package var all: [MachineSummary] { [thisMac] + servers }

    package var hasServers: Bool { !servers.isEmpty }

    /// The machine named `name`.
    package func machine(named name: String) -> MachineSummary? {
        all.first { $0.name == name }
    }

    /// The servers' folders of the project rooted at `root`, as their labels show them.
    package func serverPlaces(of root: URL) -> [MachinePlace] {
        places[root.standardizedFileURL] ?? places[root] ?? []
    }

    /// How many of `roots` live on the machine named `name`: every project lives on this Mac but those that live only
    /// on servers.
    package func projectCount(on name: String, of roots: [URL]) -> Int {
        guard name != thisMac.name else { return roots.count { serverOnly[$0.standardizedFileURL] == nil } }
        return roots.count { root in serverPlaces(of: root).contains { $0.machine.name == name } }
    }

    /// Whether Welcome lists the project rooted at `root` under its machine filter.
    package func showsOnWelcome(_ root: URL) -> Bool {
        guard let filter = welcomeFilter else { return true }
        if filter == thisMac.name { return serverOnly[root.standardizedFileURL] == nil }
        return serverPlaces(of: root).contains { $0.machine.name == filter }
    }

    /// How many projects of the group named `group` Welcome lists under its machine filter, folded or not;
    /// `projects` is every known project's root and group.
    package func welcomeCount(ofGroup group: String, in projects: [(root: URL, group: String?)]) -> Int {
        projects.count { $0.group == group && showsOnWelcome($0.root) }
    }

    /// Lists only the projects of the machine named `name` on Welcome; the machine listed already lists every
    /// project again.
    package func filterWelcome(by name: String) {
        welcomeFilter = welcomeFilter == name ? nil : name
    }

    /// Why `name` can't be the name of the server named `renaming`, `nil` when it can: the other machines keep theirs.
    package func nameProblem(_ name: String, renaming: String) -> String? {
        ServerName.problem(name, others: all.map(\.name).filter { $0 != renaming })
    }

    /// The server named `old` is named `new` now: its page stays picked, Welcome's filter and its Remove sheet stay on
    /// it.
    package func renamed(_ old: String, to new: String) {
        if selected == old { selected = new }
        if welcomeFilter == old { welcomeFilter = new }
        if removing == old { removing = new }
        if usingServer == old { usingServer = new }
        if renameRequest == old { renameRequest = nil }
        if let trip = roundTrips.removeValue(forKey: old) { roundTrips[new] = trip }
    }

    /// The round trip to the server named `name` while its host is connected; `nil` for this Mac.
    ///
    /// A reader observes that server's value alone, and its health.
    package func roundTrip(to name: String) -> RoundTrip? {
        guard let server = servers.first(where: { $0.name == name }), server.health.isConnected else { return nil }
        return roundTripBox(of: name).value
    }

    /// Notes the last round trip to the server named `name`; `nil` forgets it.
    package func setRoundTrip(_ trip: RoundTrip?, of name: String) {
        guard roundTrips[name]?.value != trip else { return }
        roundTripBox(of: name).value = trip
    }

    /// The round trip of `name`, made on first use: a reader that comes before the first heartbeat observes the box
    /// the heartbeat fills.
    private func roundTripBox(of name: String) -> MachineRoundTrip {
        if let box = roundTrips[name] { return box }
        let box = MachineRoundTrip()
        roundTrips[name] = box
        return box
    }

    /// The machine Settings › Machines shows: the one picked, else the first server, else this Mac.
    package var shown: MachineSummary {
        selected.flatMap(machine(named:)) ?? servers.first ?? thisMac
    }

    /// Opens Remove machine for the server named `name`; this Mac cannot be removed.
    ///
    /// - Parameters:
    ///   - name: The server.
    ///   - choice: What the sheet has ticked to begin with: Cancel setup ticks all.
    package func askToRemove(_ name: String, ticking choice: RemoveMachineChoice = RemoveMachineChoice()) {
        guard name != thisMac.name, machine(named: name) != nil else { return }
        removing = name
        removeChoice = choice
    }

    /// Stop drakkar-host ticked or not; unticked, Delete ~/.drakkar-host goes off with it.
    package func toggleStopHost() {
        guard removal != .stopping else { return }
        removeChoice = RemoveMachineChoice(
            stopHost: !removeChoice.stopHost,
            deleteHostFolder: removeChoice.deleteHostFolder
        )
    }

    /// Delete ~/.drakkar-host ticked or not; only with Stop drakkar-host.
    package func toggleDeleteHostFolder() {
        guard removal != .stopping else { return }
        removeChoice.deleteHostFolder = !removeChoice.deleteHostFolder && removeChoice.stopHost
    }

    /// Removes the server Remove machine asked about, with what the user ticked; Retry of a stop that failed.
    ///
    /// With Stop drakkar-host ticked the sheet stays up while the host stops: the machine leaves once it did
    /// (``removed(_:)``), and stays with the reason when it did not (``stopFailed(_:_:)``).
    package func confirmRemove() {
        confirmRemove(removeChoice)
    }

    private func confirmRemove(_ choice: RemoveMachineChoice) {
        guard let name = removing, removal != .stopping else { return }
        if choice.stopHost {
            removal = .stopping
        } else {
            removing = nil
            removal = nil
        }
        perform(.remove(name, choice))
    }

    /// Remove without stopping, after the host did not stop: the machine leaves, its host keeps running there.
    package func removeWithoutStopping() {
        confirmRemove(RemoveMachineChoice())
    }

    /// Cancel or Esc of Remove machine: nothing changes; not while the host stops.
    package func cancelRemove() {
        guard removal != .stopping else { return }
        removing = nil
        removal = nil
        removeChoice = RemoveMachineChoice()
    }

    /// Opens Use this server for the server named `name`, while Drakkar there reads as installed again.
    package func askToUseServer(_ name: String) {
        guard machine(named: name)?.health == .failed(.reinstalled) else { return }
        usingServer = name
    }

    /// Use this server of its sheet: the sheet goes, and the server takes the new install.
    package func confirmUseServer() {
        guard let name = usingServer else { return }
        usingServer = nil
        perform(.useServer(name))
    }

    /// Cancel or Esc of Use this server: nothing changes.
    package func cancelUseServer() {
        usingServer = nil
    }

    /// The server named `name` left the list: its sheets go.
    package func removed(_ name: String) {
        if usingServer == name { usingServer = nil }
        guard removing == name else { return }
        removing = nil
        removal = nil
        removeChoice = RemoveMachineChoice()
    }

    /// The host of the server named `name` did not stop: it stays in the list, its sheet says why.
    package func stopFailed(_ name: String, _ failure: HostStopFailure) {
        guard removing == name else { return }
        removal = .stopFailed(failure)
    }
}
