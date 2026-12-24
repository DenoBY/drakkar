import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// Why a sync did not bring a machine's copy of the connections up to date.
package enum ConnectionsSyncFailure: Error, Hashable, Sendable {
    /// The machine's host did not take it, or the connection to it dropped.
    case host(HostError)
    /// This Mac's connections could not be read.
    case source(ConnectionsSourceError)
}

/// How the last sync of the connections to a machine ended.
package enum ConnectionsSyncOutcome: Hashable, Sendable {
    /// The machine holds this many connections.
    case synced(Int)
    case failed(ConnectionsSyncFailure, at: Date)
}

/// A connection bound only to projects that have no place on a server, which it does not get there.
package struct LeftOutConnection: Hashable, Sendable {
    package var connection: String
    /// The root on this Mac of the first of its projects.
    package var project: String

    package init(connection: String, project: String) {
        self.connection = connection
        self.project = project
    }
}

/// What the app tells a sync of the connections.
@MainActor
package protocol ConnectionsSyncDelegate: AnyObject {
    /// The root on the machine `hostId` of the place of the project at `root` on this Mac; `nil` without one.
    func placeRoot(ofProjectAt root: String, on hostId: HostID) -> String?
}

/// What the machine list does as the syncs of the connections end.
@MainActor
package protocol ConnectionsSyncOutcomeDelegate: AnyObject {
    /// Takes a change of ``ConnectionsSyncRunner/outcomes`` or ``ConnectionsSyncRunner/leftOut``.
    func connectionsSyncChanged()
}

/// Brings each server's copy of this Mac's connections to what this Mac allowed: after every change of them, when the
/// server connects, and when the user turns its Sync connections off, which erases the copy there.
///
/// Each server has one sync at a time; changes that come during one start another after it. Changes close together
/// go as one, ``debounce`` after the last.
@MainActor
@Observable
package final class ConnectionsSyncRunner {
    /// How the last sync to each server ended, by its name; none for one not synced this run yet.
    package private(set) var outcomes: [String: ConnectionsSyncOutcome] = [:]
    /// The connections each server did not get at its last sync as their project has no place there, by its name.
    package private(set) var leftOut: [String: [LeftOutConnection]] = [:]
    /// Finds the places of the projects on the servers.
    @ObservationIgnored package weak var delegate: (any ConnectionsSyncDelegate)?
    /// Told after ``outcomes`` or ``leftOut`` changes.
    @ObservationIgnored package weak var outcomeDelegate: (any ConnectionsSyncOutcomeDelegate)?

    @ObservationIgnored private let machines: MachineStore
    @ObservationIgnored private let source: any ConnectionsSourceReading
    /// Shows each sync while it runs.
    @ObservationIgnored private weak var activities: ActivityCenter?
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let wait: @Sendable (Duration) async -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var lanes: [String: Lane] = [:]
    /// The servers that answered when last looked: one that answers anew catches up.
    @ObservationIgnored private var reached: Set<String> = []
    @ObservationIgnored private var isStarted = false
    /// The renames of connections each server's sign-ins still have to follow, by its name, in order: they go before
    /// the next sync brings the copy there, which would erase a sign-in under the old name with its connection.
    @ObservationIgnored private(set) var renames: [String: [ConnectionRename]] = [:] {
        didSet { renameQueue?.save(renames) }
    }
    /// Keeps ``renames`` across launches: a server offline at the rename may answer only after one.
    @ObservationIgnored private let renameQueue: SignInRenameQueue?
    /// How many changes that rename connections are under way: a sync waits for their renames.
    @ObservationIgnored private var renamesUnderWay = 0

    /// The syncs of one server.
    private struct Lane {
        var waiting: Task<Void, Never>?
        var running: Task<Void, Never>?
        /// The sync ``running`` runs: one of a lane forgotten since must not end the next lane's.
        var run: UUID?
        /// A change came while a sync ran: another follows it.
        var again = false
        /// The user asked for the next sync, so Keychain may ask them.
        var asking = false
    }

    private static let log = DrakkarLog(.automations)

    /// - Parameters:
    ///   - machines: The servers, their consent and their clients.
    ///   - source: Reads this Mac's allowed connections and their values.
    ///   - renameQueue: Keeps the renames the servers' sign-ins wait for; `nil` keeps them only in memory.
    ///   - activities: Shows each sync while it runs; `nil` shows none.
    ///   - debounce: How long a change waits for the next before its sync starts.
    ///   - wait: Waits out a debounce; returns early when its task is cancelled.
    ///   - now: The current moment, for when a sync failed.
    package init(
        machines: MachineStore,
        source: any ConnectionsSourceReading,
        renameQueue: SignInRenameQueue? = nil,
        activities: ActivityCenter?,
        debounce: Duration = .seconds(1),
        wait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        now: @escaping () -> Date = Date.init
    ) {
        self.machines = machines
        self.source = source
        self.renameQueue = renameQueue
        self.activities = activities
        renames = renameQueue?.load() ?? [:]
        self.debounce = debounce
        self.wait = wait
        self.now = now
    }

    /// True while no sync waits or runs.
    var isIdle: Bool {
        lanes.values.allSatisfy { $0.waiting == nil && $0.running == nil }
    }

    /// Starts syncing, once the connections' files are read and their names settled: every server that answers now
    /// catches up.
    package func start() {
        guard !isStarted else { return }
        isStarted = true
        reached = []
        reachChanged()
    }

    /// Stops every sync, before the app quits.
    package func stop() {
        isStarted = false
        for lane in lanes.values {
            lane.waiting?.cancel()
            lane.running?.cancel()
        }
        lanes = [:]
    }

    // MARK: - What starts a sync

    /// The allowed connections or their values changed: every server that syncs them follows.
    package func connectionsChanged() {
        for server in machines.servers where server.syncConnections { schedule(server.name) }
    }

    /// The places of the projects on the machine `hostId` changed: its copy follows the roots of bound folders.
    package func placesChanged(on hostId: HostID) {
        guard let name = machines.serverName(of: hostId), machines.server(named: name)?.syncConnections == true
        else { return }
        schedule(name)
    }

    /// The user turned Sync connections of the server `name` on or off: off erases its copy.
    package func consentChanged(_ name: String) {
        schedule(name)
    }

    /// A change that may rename connections starts: no sync brings a copy until its renames are known.
    func renamesStarting() {
        renamesUnderWay += 1
    }

    /// The change ``renamesStarting()`` told of ended with `done`: each server that syncs connections gets them before
    /// its next copy, even one that answers only later.
    func renamesEnded(_ done: [ConnectionRename]) {
        renamesUnderWay = max(0, renamesUnderWay - 1)
        let moved = done.filter { $0.from != $0.to }
        if !moved.isEmpty {
            for server in machines.servers where server.syncConnections { renames[server.name, default: []] += moved }
        }
        connectionsChanged()
    }

    /// The user removed the server `name`: the renames it waited for go with it.
    func removed(_ name: String) {
        renames[name] = nil
    }

    /// Syncs to the server `name` again now, as Retry asks: Keychain may ask the user.
    package func retry(_ name: String) {
        schedule(name, after: .zero, asking: true)
    }

    /// Looks at which servers answer: one that answers anew catches up, one that stopped ends its sync, one removed
    /// is forgotten.
    package func reachChanged() {
        let kept = Set(machines.servers.map(\.name))
        for name in lanes.keys where !kept.contains(name) { endSyncs(of: name) }
        if outcomes.keys.contains(where: { !kept.contains($0) }) || leftOut.keys.contains(where: { !kept.contains($0) })
        {
            outcomes = outcomes.filter { kept.contains($0.key) }
            leftOut = leftOut.filter { kept.contains($0.key) }
            outcomeDelegate?.connectionsSyncChanged()
        }
        guard isStarted else { return }
        let now = Set(machines.reached.keys).intersection(kept)
        let anew = now.subtracting(reached)
        for name in reached.subtracting(now) { endSyncs(of: name) }
        reached = now
        for name in anew.sorted() { schedule(name) }
    }

    /// The server named `old` is named `new` now: what its syncs found stays its own, and its copy takes the new
    /// name, which the reason of a run refused for want of a key names.
    func renamed(_ old: String, to new: String) {
        if let lane = lanes.removeValue(forKey: old) {
            lane.waiting?.cancel()
            lane.running?.cancel()
        }
        if reached.remove(old) != nil { reached.insert(new) }
        if let outcome = outcomes.removeValue(forKey: old) { outcomes[new] = outcome }
        if let left = leftOut.removeValue(forKey: old) { leftOut[new] = left }
        if let queued = renames.removeValue(forKey: old) { renames[new] = queued }
        schedule(new)
    }

    private func endSyncs(of name: String) {
        lanes[name]?.waiting?.cancel()
        lanes[name]?.running?.cancel()
        lanes[name] = nil
    }

    // MARK: - Running

    private func schedule(_ name: String, after delay: Duration? = nil, asking: Bool = false) {
        guard isStarted else { return }
        var lane = lanes[name] ?? Lane()
        lane.asking = lane.asking || asking
        if lane.running != nil {
            lane.again = true
            lanes[name] = lane
            return
        }
        lane.waiting?.cancel()
        let delay = delay ?? debounce
        lane.waiting = Task { [weak self, wait] in
            if delay > .zero { await wait(delay) }
            guard !Task.isCancelled else { return }
            self?.run(name)
        }
        lanes[name] = lane
    }

    private func run(_ name: String) {
        guard var lane = lanes[name], lane.running == nil else { return }
        let asking = lane.asking
        let run = UUID()
        lane.asking = false
        lane.waiting = nil
        lane.run = run
        let activity = activities?.begin(
            "Syncing connections to \(name)",
            on: .server(name),
            by: asking ? .user : .automatic,
            afterQuit: .catchesUpOnLaunch
        )
        lane.running = Task { [weak self] in
            await self?.sync(name, asking: asking)
            activity?.end()
            self?.ended(name, run: run)
        }
        lanes[name] = lane
    }

    private func ended(_ name: String, run: UUID) {
        guard var lane = lanes[name], lane.run == run else { return }
        lane.running = nil
        lane.run = nil
        let again = lane.again
        lane.again = false
        lanes[name] = lane
        if again { schedule(name) }
    }

    /// Brings the server's copy to what this Mac allowed, or to none when its Sync connections is off; a server that
    /// does not answer catches up when it does.
    private func sync(_ name: String, asking: Bool) async {
        guard let (hostId, client) = answering(name), let syncs = machines.server(named: name)?.syncConnections
        else { return }
        let target: ConnectionsSource
        var left: [LeftOutConnection] = []
        if syncs {
            do throws(ConnectionsSourceError) {
                let allowed = try await source.read(asking: asking)
                target = source(for: allowed, on: hostId, named: name)
                left = leftOut(of: allowed, on: hostId)
            } catch .renaming {
                // The rename's end changes the connections again, and that sync takes the new names.
                return
            } catch {
                note(.failed(.source(error), at: now()), of: name)
                Self.log.error("Connections not read for a sync", error: error)
                return
            }
        } else {
            target = .none
        }
        // Re-check after await: the server may have gone, another host answer at its address, or the user take back
        // the consent while the values were read; the sync that change asked for follows this one.
        guard !Task.isCancelled, answering(name)?.hostId == hostId,
            machines.server(named: name)?.syncConnections == syncs
        else { return }
        // Its end syncs again, with the renames it made.
        if syncs, renamesUnderWay > 0 { return }
        if leftOut[name, default: []] != left {
            leftOut[name] = left.isEmpty ? nil : left
            outcomeDelegate?.connectionsSyncChanged()
        }
        if !syncs, renames[name] != nil { renames[name] = nil }
        await bring(target, to: name, hostId: hostId, client: client)
    }

    /// Brings the server's copy to `target`, its sign-ins of renamed connections first.
    private func bring(_ target: ConnectionsSource, to name: String, hostId: HostID, client: HostClient) async {
        do throws(HostError) {
            try await deliverRenames(to: name, client: client)
            guard !Task.isCancelled, answering(name)?.hostId == hostId else { return }
            let report = try await ConnectionsSync.bring(HostConnections(client: client), to: target)
            guard !Task.isCancelled else { return }
            note(.synced(target.connections.count), of: name)
            if !report.isEmpty {
                Self.log.notice(
                    """
                    Synced connections to a server: \(report.put.count) put, \(report.removed.count) removed, \
                    \(report.secretsPut.count) values put, \(report.secretsRemoved.count) values removed
                    """,
                    detail: name
                )
            }
        } catch {
            guard !Task.isCancelled else { return }
            note(.failed(.host(error), at: now()), of: name)
            Self.log.error(
                "Connections not synced to a server: \(error.kind)",
                detail: name
            )
        }
    }

    /// Moves the server's sign-ins of renamed connections to their new names; the renames stay queued until it took
    /// them.
    private func deliverRenames(to name: String, client: HostClient) async throws(HostError) {
        guard let queued = renames[name], !queued.isEmpty else { return }
        let host = HostConnections(client: client)
        for rename in queued { try await host.renameSignIn(from: rename.from, to: rename.to) }
        // Renames that came meanwhile stay for the next sync.
        let left = Array((renames[name] ?? []).dropFirst(queued.count))
        renames[name] = left.isEmpty ? nil : left
    }

    /// The host id and client of the server `name` while its host answers as the one it saved.
    private func answering(_ name: String) -> (hostId: HostID, client: HostClient)? {
        guard let saved = machines.server(named: name)?.hostId.map(HostID.init(rawValue:)),
            machines.reached[name]?.hostId == saved, let client = machines.link(of: name)?.client
        else { return nil }
        return (saved, client)
    }

    /// What the machine `hostId` gets of `allowed`: a connection bound to the places there of its projects that have
    /// one; none bound only to projects without a place there, as binding to projects keeps a connection off machines
    /// without them, Scratch there too; an SSH connection with the path of the machine's own key there and nothing of
    /// the Mac's key or of another machine's.
    private func source(for allowed: AllowedConnections, on hostId: HostID, named name: String) -> ConnectionsSource {
        var connections: [SyncedConnection] = []
        for allowedConnection in allowed.connections {
            var connection = allowedConnection.forMachine(hostId.rawValue, named: name)
            guard let binding = binding(of: connection, on: hostId) else { continue }
            connection.binding = binding
            // A name the machine can't keep as a file would refuse the whole sync.
            guard SyncedConnection.isValidName(connection.name) else { continue }
            connections.append(connection)
        }
        let names = Set(connections.map(\.name))
        let secrets = allowed.secrets.filter { names.contains($0.key.connection) && $0.key.isValid }
        return ConnectionsSource(connections: connections, secrets: secrets)
    }

    /// The connections of `allowed` the machine `hostId` does not get as none of their projects has a place there.
    private func leftOut(of allowed: AllowedConnections, on hostId: HostID) -> [LeftOutConnection] {
        allowed.connections.compactMap { connection in
            guard binding(of: connection, on: hostId) == nil, let root = connection.binding.projects.sorted().first
            else { return nil }
            return LeftOutConnection(connection: connection.name, project: root)
        }
    }

    /// Who `connection` goes to on the machine `hostId`: the places there of its projects, or every project there;
    /// `nil` when it is bound and none of them is there.
    private func binding(of connection: SyncedConnection, on hostId: HostID) -> ConnectionBinding? {
        let bound = connection.binding
        guard !bound.isEmpty else { return bound }
        let places = ConnectionBinding(
            projects: bound.projects.sorted().compactMap { delegate?.placeRoot(ofProjectAt: $0, on: hostId) },
            allProjects: bound.allProjects
        )
        return places.isEmpty ? nil : places
    }

    private func note(_ outcome: ConnectionsSyncOutcome, of name: String) {
        guard outcomes[name] != outcome else { return }
        outcomes[name] = outcome
        outcomeDelegate?.connectionsSyncChanged()
    }
}
