import DrakkarModel
import DrakkarProtocol
import Foundation

/// An open project whose backlog and shared settings the machines keep replicas of: its root on this Mac and its
/// places on the servers.
package struct ReplicatedProject: Hashable, Sendable {
    /// The project's root on this Mac, normalized: this Mac's replicas are kept under it.
    package var root: String
    /// The project's root on each server it has a place on, as that machine spells it: its replicas there are kept
    /// under it.
    package var places: [HostID: String]
    /// What its machines keep replicas of: a repository of a folder of several shares only its settings, its
    /// backlog being the folder's.
    package var data: Set<ReplicatedData>

    package init(
        root: String,
        places: [HostID: String],
        data: Set<ReplicatedData> = [.backlog, .sharedPreferences]
    ) {
        self.root = root
        self.places = places
        self.data = data
    }
}

/// What the app tells and does for the sync of the replicas.
@MainActor
package protocol ReplicaRunnerDelegate: AnyObject {
    /// The open projects with their places, normalized roots first.
    func replicatedProjects() -> [ReplicatedProject]
    /// Sends what this Mac's window changed of the data and waits for it to reach this Mac's host.
    func flushReplicated(_ data: ReplicatedData) async
}

/// Brings the replicas of the open projects' backlogs and shared settings on this Mac and on the servers together
/// (``ReplicaSync``, this Mac the hub): when a server with a place of the project answers, and after a change of
/// either on any of the machines, this Mac's own changes once they reached its host.
///
/// A project with no server answering is never synced: its replicas stay in the layout an older Drakkar reads. Each
/// project has one sync at a time; changes that come during one start another after it, and changes close together
/// go as one, ``debounce`` after the last. A sync's own writes tell of a change too: the sync after finds nothing to
/// send and writes nothing, so it ends there.
@MainActor
package final class ReplicaRunner {
    /// Tells the open projects and sends what the window changed; without one, there is nothing to sync.
    package weak var delegate: (any ReplicaRunnerDelegate)?

    private let machines: MachineStore
    private let debounce: Duration
    private let wait: @Sendable (Duration) async -> Void
    private var lanes: [String: Lane] = [:]
    /// The projects' places on servers that answer, as last looked: a place whose server answers anew catches up.
    private var answering: Set<Place> = []
    /// The following of each machine's changes, by its host id, with the client it follows through.
    private var following: [HostID: (client: HostClient, task: Task<Void, Never>)] = [:]
    private var isStarted = false
    /// How many changes the machines told, a following's first word too: a test waits for one to be heard.
    private(set) var heard = 0

    /// The syncs of one project.
    private struct Lane {
        var waiting: Task<Void, Never>?
        var running: Task<Void, Never>?
        /// The sync ``running`` runs: one of a lane forgotten since must not end the next lane's.
        var run: UUID?
        /// What the next sync brings together.
        var data: Set<ReplicatedData> = []
    }

    /// A project's place on a server.
    private struct Place: Hashable {
        var root: String
        var hostId: HostID
    }

    private static let log = DrakkarLog(.machines)

    /// - Parameters:
    ///   - machines: The machines and the clients of their hosts.
    ///   - debounce: How long a change waits for the next before its sync starts.
    ///   - wait: Waits out a debounce; returns early when its task is cancelled.
    package init(
        machines: MachineStore,
        debounce: Duration = .seconds(1),
        wait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.machines = machines
        self.debounce = debounce
        self.wait = wait
    }

    /// The open projects with their places, as the app tells them.
    private var openProjects: [ReplicatedProject] {
        delegate?.replicatedProjects() ?? []
    }

    /// True while no sync waits or runs.
    var isIdle: Bool {
        lanes.values.allSatisfy { $0.waiting == nil && $0.running == nil }
    }

    /// Starts following the machines' changes and syncing, once the windows are restored: every project with a place
    /// on a server that answers catches up.
    package func start() {
        guard !isStarted else { return }
        isStarted = true
        answering = []
        follow(machines.thisMac.id, client: machines.thisMac.client)
        refresh()
    }

    /// Stops every sync and following, before the app quits.
    package func stop() {
        isStarted = false
        for lane in lanes.values {
            lane.waiting?.cancel()
            lane.running?.cancel()
        }
        lanes = [:]
        for followed in following.values { followed.task.cancel() }
        following = [:]
        answering = []
    }

    // MARK: - What starts a sync

    /// Looks at the open projects, their places and which servers answer: a place whose server answers anew catches
    /// up, a project closed is forgotten.
    package func refresh() {
        guard isStarted else { return }
        let projects = openProjects
        let open = Set(projects.map(\.root))
        for root in lanes.keys where !open.contains(root) {
            lanes[root]?.waiting?.cancel()
            lanes[root]?.running?.cancel()
            lanes[root] = nil
        }
        var servers: [HostID: HostClient] = [:]
        for server in machines.servers {
            guard let id = server.hostId.map(HostID.init(rawValue:)), let client = client(of: id) else { continue }
            servers[id] = client
        }
        for (id, followed) in following where id != machines.thisMac.id && servers[id] == nil {
            followed.task.cancel()
            following[id] = nil
        }
        for (id, client) in servers { follow(id, client: client) }
        let now = Set(
            projects.flatMap { project in
                project.places.keys.filter { servers[$0] != nil }.map { Place(root: project.root, hostId: $0) }
            }
        )
        let anew = now.subtracting(answering)
        answering = now
        for project in projects where anew.contains(where: { $0.root == project.root }) {
            schedule(project, project.data)
        }
    }

    /// The machine `hostId` told of a change of `data` of the project it keeps under `key`; `nil` when it cannot tell
    /// which, as when its following starts.
    func changed(on hostId: HostID, _ data: ReplicatedData, key: String?) {
        let isThisMac = hostId == machines.thisMac.id
        for project in openProjects {
            if let key {
                let kept = isThisMac ? project.root : project.places[hostId].map(Self.trimmed)
                guard kept == (isThisMac ? PathKey.normalized(URL(filePath: key)) : Self.trimmed(key)) else { continue }
            } else if !isThisMac, project.places[hostId] == nil {
                continue
            }
            schedule(project, [data])
        }
        heard += 1
    }

    // MARK: - Running

    /// Schedules a sync of `data` of the project at `root` while it is open.
    private func schedule(_ root: String, _ data: Set<ReplicatedData>) {
        guard let project = openProjects.first(where: { $0.root == root }) else { return }
        schedule(project, data)
    }

    /// Schedules a sync of what `project` replicates of `data`.
    private func schedule(_ project: ReplicatedProject, _ data: Set<ReplicatedData>) {
        let root = project.root
        let data = data.intersection(project.data)
        guard isStarted, !data.isEmpty, hasSpokes(project) else { return }
        var lane = lanes[root] ?? Lane()
        lane.data.formUnion(data)
        guard lane.running == nil else {
            // It goes once the running sync ends.
            lanes[root] = lane
            return
        }
        lane.waiting?.cancel()
        lane.waiting = Task { [weak self, wait, debounce] in
            await wait(debounce)
            guard !Task.isCancelled else { return }
            self?.run(root)
        }
        lanes[root] = lane
    }

    private func run(_ root: String) {
        guard var lane = lanes[root], lane.running == nil else { return }
        let data = lane.data
        let run = UUID()
        lane.data = []
        lane.waiting = nil
        lane.run = run
        lane.running = Task { [weak self] in
            await self?.sync(root, data)
            self?.ended(root, run: run)
        }
        lanes[root] = lane
    }

    private func ended(_ root: String, run: UUID) {
        guard var lane = lanes[root], lane.run == run else { return }
        lane.running = nil
        lane.run = nil
        let pending = lane.data
        lane.data = []
        lanes[root] = lane
        if !pending.isEmpty { schedule(root, pending) }
    }

    /// Brings the project's replicas of `data` on this Mac and on its servers that answer together; a server that
    /// does not answer catches up when it does.
    private func sync(_ root: String, _ data: Set<ReplicatedData>) async {
        for kind in [ReplicatedData.backlog, .sharedPreferences] where data.contains(kind) {
            // This Mac's replica first takes what its window changed.
            await delegate?.flushReplicated(kind)
            // Re-check after await: the project may have closed, or its servers gone.
            guard !Task.isCancelled, let (hub, spokes) = peers(of: root), !spokes.isEmpty else { return }
            do throws(HostError) {
                let failures = try await ReplicaSync(kind).run(hub: hub, spokes: spokes.map(\.peer))
                for (spoke, failure) in zip(spokes, failures) {
                    guard let failure, !Task.isCancelled else { continue }
                    Self.log.error(
                        "\(Self.name(kind)) not synced with a server: \(failure.kind)",
                        detail: spoke.name
                    )
                }
            } catch {
                guard !Task.isCancelled else { return }
                Self.log.error("\(Self.name(kind)) not synced: this Mac's \(error.kind)")
            }
        }
    }

    /// This Mac's replica of the project at `root` and those of its places on servers that answer, with the
    /// servers' names; `nil` for a project not open.
    private func peers(of root: String) -> (hub: ReplicaPeer, spokes: [(peer: ReplicaPeer, name: String)])? {
        guard let project = openProjects.first(where: { $0.root == root }) else { return nil }
        let hub = ReplicaPeer(client: machines.thisMac.client, project: root)
        let spokes = project.places.sorted { $0.key.rawValue < $1.key.rawValue }.compactMap { id, path in
            client(of: id).flatMap { client in
                machines.serverName(of: id).map { (ReplicaPeer(client: client, project: Self.trimmed(path)), $0) }
            }
        }
        return (hub, spokes)
    }

    /// True when `project` has a place on a server that answers.
    private func hasSpokes(_ project: ReplicatedProject) -> Bool {
        project.places.keys.contains { client(of: $0) != nil }
    }

    /// The client of the server `hostId` while its host answers as the one it saved.
    private func client(of hostId: HostID) -> HostClient? {
        guard let name = machines.serverName(of: hostId), machines.reached[name]?.hostId == hostId else { return nil }
        return machines.link(of: name)?.client
    }

    /// Follows what the machine `hostId` tells of changes of the backlogs and settings through `client`, once per
    /// client: every change, this Mac's own window's too, as it reached the host.
    private func follow(_ hostId: HostID, client: HostClient) {
        if let followed = following[hostId], followed.client === client { return }
        following[hostId]?.task.cancel()
        let deliveries = client.follow([.backlog, .preferences], afterLag: .whereItStopped)
        let task = Task { [weak self] in
            for await delivery in deliveries {
                guard let self else { return }
                switch delivery {
                case .snapshot:
                    // A change before the following, or in a gap of the journal, is not told.
                    changed(on: hostId, .backlog, key: nil)
                    changed(on: hostId, .sharedPreferences, key: nil)
                case .event(let event):
                    let data: ReplicatedData = event.topic == .backlog ? .backlog : .sharedPreferences
                    changed(on: hostId, data, key: event.key)
                }
            }
        }
        following[hostId] = (client, task)
    }

    /// A server's path without a trailing slash, as its host keys a project: its links are its own to resolve.
    static func trimmed(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private static func name(_ data: ReplicatedData) -> String {
        switch data {
        case .backlog: "Backlog"
        case .sharedPreferences: "Shared settings"
        }
    }
}
