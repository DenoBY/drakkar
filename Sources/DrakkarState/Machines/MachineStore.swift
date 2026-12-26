import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// A machine Drakkar works on, and the client of its host.
package struct Machine: Identifiable, Sendable {
    package let id: HostID
    /// The client of the machine's host: the only way to the machine's data.
    package let client: HostClient
}

/// The way to a server's host that keeps its client connected: ssh, reconnects, installs of this build's host.
nonisolated package protocol ServerLink: Sendable {
    /// The machine's client: every call to its host goes through it.
    var client: HostClient { get }
    /// Starts connecting and keeps the connection up until `stop()`.
    func start() async
    /// Tries again now, also after a problem only the user could fix.
    func reconnectNow() async
    /// Disconnects for good and stops Drakkar's ssh master.
    func stop() async
}

/// What the app does as the servers of the machine list change.
@MainActor
protocol MachineStoreDelegate: AnyObject {
    /// Takes a change of ``MachineStore/reached``: the app opens and grays the places of the servers with it.
    func reachChanged()
    /// Takes the name of a server whose Sync connections the user turned on or off.
    func syncConnectionsChanged(of name: String)
    /// Takes a server renamed, in the same turn: what the app keeps by the old name goes to the new one.
    func serverRenamed(_ old: String, to new: String)
    /// Takes a server once it left the list, whether it answered or not.
    func serverRemoved(_ server: SavedServer)
    /// Takes the host a server had once it took a new one (``MachineStore/takeNewHost(_:for:)``): the app forgets the
    /// places of the old one.
    func hostReplaced(_ old: HostID)
}

/// The machines and the clients of their hosts: this Mac, whose host runs in the app, and the servers of the
/// machine list.
@MainActor
@Observable
package final class MachineStore: Service {
    /// This Mac: its host's engine runs in the app, behind the same client as a server's.
    package let thisMac: Machine
    /// The servers, in the order they were added.
    package private(set) var servers: [SavedServer] = []
    /// The id this Mac goes by on the servers' hosts; known once the list is loaded.
    package private(set) var clientId: String?
    /// The servers whose host answers now, by name: what the window shows of their places is live.
    package private(set) var reached: [String: ServerReach] = [:]
    /// Told of the changes of the servers: what they answer, their names, their hosts, their leaving.
    @ObservationIgnored weak var delegate: (any MachineStoreDelegate)?
    /// What this Mac last knew of each server, by its host id, as read at the start and kept since.
    @ObservationIgnored var caches: [HostID: MachineCache] = [:]
    @ObservationIgnored private var links: [String: any ServerLink] = [:]
    @ObservationIgnored private var list: (any MachineListStore)?
    @ObservationIgnored private var makeLink: ((SavedServer, String) -> any ServerLink)?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private let connectToThisMac: @Sendable () async -> any HostTransport
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var connecting: Task<Void, Never>?
    @ObservationIgnored private var isStopped = false
    /// The connection ended while an attempt to connect still ran: the attempt tries again when it ends.
    @ObservationIgnored private var endedDuringAttempt = false
    @ObservationIgnored private var retryDelay = MachineStore.firstRetryDelay
    /// Whether the first attempt to connect ended connected; `nil` while it runs.
    @ObservationIgnored private var firstAttemptConnected: Bool?
    @ObservationIgnored private var firstAttemptWaiters: [CheckedContinuation<Bool, Never>] = []

    private static let log = DrakkarLog(.machines)
    private static let firstRetryDelay = Duration.milliseconds(100)
    private static let longestRetryDelay = Duration.seconds(5)

    package init(thisMac host: LocalHost) {
        thisMac = Machine(id: host.hostId, client: host.client)
        connectToThisMac = host.connect
    }

    /// Gives the store its saved servers and how to reach one; call it before ``start()``, which loads them.
    ///
    /// - Parameters:
    ///   - list: Where the machine list is kept.
    ///   - makeLink: Makes the link of a saved server, with the id this Mac goes by on its host; it does not start.
    package func keepServers(
        in list: any MachineListStore,
        makeLink: @escaping (SavedServer, _ client: String) -> any ServerLink
    ) {
        self.list = list
        self.makeLink = makeLink
    }

    /// Connects to this Mac's host, and again whenever the connection ends: this Mac is always online; loads the
    /// saved servers and starts their links.
    package func start() {
        guard watch == nil, !isStopped else { return }
        loadServers()
        // The task holds the client's state changes, not the client: they finish when the client goes.
        let changes = thisMac.client.stateChanges
        watch = Task { [weak self] in
            for await state in changes {
                self?.follow(state)
            }
        }
        connect(after: .zero)
    }

    /// Waits for the first attempt to connect to this Mac's host to end.
    ///
    /// - Returns: True when it connected; false when it did not, such as when the host never answered the handshake,
    ///   or the store stopped first.
    func firstAttempt() async -> Bool {
        if let firstAttemptConnected { return firstAttemptConnected }
        return await withCheckedContinuation { firstAttemptWaiters.append($0) }
    }

    /// Closes the connections and stops Drakkar's ssh masters, before the app quits.
    package func stop() async {
        isStopped = true
        endFirstAttempt(connected: false)
        watch?.cancel()
        connecting?.cancel()
        watch = nil
        connecting = nil
        await loading?.value
        let links = Array(links.values)
        self.links = [:]
        await withTaskGroup(of: Void.self) { group in
            for link in links { group.addTask { await link.stop() } }
        }
        await saving?.value
        await thisMac.client.disconnect()
    }

    // MARK: - Servers

    /// Waits until the saved servers are loaded; at once when there is no list.
    package func serversLoaded() async {
        await loading?.value
    }

    /// The link of the server named `name`.
    package func link(of name: String) -> (any ServerLink)? {
        links[name]
    }

    /// Whether `client` is the client of a server whose host answers now; false for one known offline.
    func isReached(through client: HostClient) -> Bool {
        reached.keys.contains { links[$0]?.client === client }
    }

    /// The server named `name`.
    package func server(named name: String) -> SavedServer? {
        servers.first { $0.name == name }
    }

    /// A name for a new server like `name` that no server has yet: `dev-4`, else `dev-4-2` and on.
    package func freeName(like name: String) -> String {
        let taken = Set(servers.map(\.name) + [thisMac.client.clientInfo.name])
        return NumberedName.free(name) { taken.contains($0) }
    }

    /// Adds a server that Connect a server reached, with the link its setup started or will start; a server of the
    /// same name is replaced.
    ///
    /// - Parameters:
    ///   - server: The server.
    ///   - link: Its link; the setup starts it.
    package func add(_ server: SavedServer, link: any ServerLink) {
        guard !isStopped else { return }
        if let old = links[server.name] { Task { await old.stop() } }
        servers.removeAll { $0.name == server.name }
        servers.append(server)
        links[server.name] = link
        save()
    }

    /// Changes what is kept of the server named `name` and saves it; nothing when there is none.
    package func update(_ name: String, _ change: (inout SavedServer) -> Void) {
        guard let index = servers.firstIndex(where: { $0.name == name }) else { return }
        var server = servers[index]
        change(&server)
        // The name keys the list: a change cannot move it.
        server.name = name
        guard server != servers[index] else { return }
        let syncChanged = server.syncConnections != servers[index].syncConnections
        servers[index] = server
        save()
        if syncChanged { delegate?.syncConnectionsChanged(of: name) }
    }

    /// Why `name` can't be a server's name, `nil` when it can; `renaming` is the server that would take it.
    package func nameProblem(_ name: String, renaming: String? = nil) -> String? {
        let others = servers.map(\.name).filter { $0 != renaming } + [thisMac.client.clientInfo.name]
        return ServerName.problem(name, others: others)
    }

    /// Renames the server named `name`: its link, what its host told and the app's holders of the name go to the new
    /// one at once, so a server online stays online and its agents and terminals go on; nothing on the server changes.
    ///
    /// - Returns: Why it was not renamed; `nil` once it was, or when the name is its own.
    @discardableResult
    package func rename(_ name: String, to newName: String) -> String? {
        let newName = ServerName.trimmed(newName)
        guard let index = servers.firstIndex(where: { $0.name == name }) else { return "The server is gone." }
        guard newName != name else { return nil }
        if let problem = nameProblem(newName, renaming: name) { return problem }
        servers[index].name = newName
        if let link = links.removeValue(forKey: name) { links[newName] = link }
        if let reach = reached.removeValue(forKey: name) { reached[newName] = reach }
        save()
        delegate?.serverRenamed(name, to: newName)
        return nil
    }

    /// Takes `host` for the server named `name` in place of the host it had, as Use this server asks once Drakkar was
    /// installed there again: the server keeps its name, how ssh reaches it and its Sync; what lived in the old install
    /// — its setup, Claude sign-in and the facts its host told — goes, and the app forgets the places there.
    ///
    /// - Parameters:
    ///   - host: The new install's host; `nil` while it has no id yet: the server takes the first that answers.
    ///   - name: The server.
    package func takeNewHost(_ host: HostID?, for name: String) {
        guard let server = server(named: name), server.hostId != host?.rawValue else { return }
        let old = server.hostId.map(HostID.init(rawValue:))
        update(name) { server in
            server.hostId = host?.rawValue
            for agent in server.agents {
                server[agent]?.signInMethod = nil
                server[agent]?.tokenSince = nil
            }
            server.setupFinished = false
            server.setupStep = nil
            server.setupCardDone = nil
            server.known = nil
        }
        if let old { delegate?.hostReplaced(old) }
    }

    /// Notes that the host of the server named `name` answers, and what it told of itself.
    package func noteReached(_ name: String, _ reach: ServerReach) {
        guard reached[name] != reach else { return }
        reached[name] = reach
        delegate?.reachChanged()
    }

    /// Notes that the host of the server named `name` stopped answering.
    package func noteUnreached(_ name: String) {
        guard reached.removeValue(forKey: name) != nil else { return }
        delegate?.reachChanged()
    }

    /// The name of the server whose host has the id `id`; `nil` for this Mac and a server not in the list.
    package func serverName(of id: HostID) -> String? {
        servers.first { $0.hostId == id.rawValue }?.name
    }

    /// Removes the server named `name` from the list and stops its link; nothing on the server is touched.
    package func remove(_ name: String) async {
        let removed = server(named: name)
        servers.removeAll { $0.name == name }
        noteUnreached(name)
        if let removed { delegate?.serverRemoved(removed) }
        let link = links.removeValue(forKey: name)
        save()
        await link?.stop()
    }

    private func loadServers() {
        guard let list, let makeLink else { return }
        loading = Task { [weak self] in
            let saved = await list.load()
            guard let self, !isStopped else { return }
            clientId = saved.client
            // A server added while the list was read is newer than the list's of its name.
            let added = servers
            servers = saved.servers.filter { server in !added.contains { $0.name == server.name } } + added
            for server in saved.servers where links[server.name] == nil {
                let link = makeLink(server, saved.client)
                links[server.name] = link
                Task { await link.start() }
            }
            // A new list keeps its client id from the start.
            save()
        }
    }

    /// Writes the list after the writes before it, so the last change is the one on disk.
    private func save() {
        guard let list, let clientId else { return }
        let snapshot = MachineList(client: clientId, servers: servers)
        saving = Task { [previous = saving] in
            await previous?.value
            do throws(PersistenceError) {
                try await list.save(snapshot)
            } catch {
                Self.log.error("machines.json not saved", error: error)
            }
        }
    }

    private func follow(_ state: HostClient.State) {
        switch state {
        case .connected:
            retryDelay = Self.firstRetryDelay
        case .disconnected:
            guard !isStopped else { return }
            guard connecting == nil else {
                endedDuringAttempt = true
                return
            }
            retry()
        case .connecting:
            break
        }
    }

    private func connect(after delay: Duration) {
        let client = thisMac.client
        let connectToThisMac = connectToThisMac
        connecting = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let transport = await connectToThisMac()
            var connected = false
            do throws(HostError) {
                try await client.connect(over: transport)
                connected = true
            } catch {
                // A handshake cut short by `stop()` is the app quitting, not a failure.
                if !Task.isCancelled {
                    Self.log.error("This Mac's host did not connect: \(error.kind)")
                }
            }
            self?.attemptEnded(connected: connected)
        }
    }

    private func attemptEnded(connected: Bool) {
        connecting = nil
        endFirstAttempt(connected: connected)
        guard endedDuringAttempt else { return }
        endedDuringAttempt = false
        if !isStopped { retry() }
    }

    /// Tells the waiters of ``firstAttempt()`` how the first attempt ended; later attempts tell nothing.
    private func endFirstAttempt(connected: Bool) {
        guard firstAttemptConnected == nil else { return }
        firstAttemptConnected = connected
        for waiter in firstAttemptWaiters { waiter.resume(returning: connected) }
        firstAttemptWaiters = []
    }

    private func retry() {
        connect(after: retryDelay)
        retryDelay = min(retryDelay * 2, Self.longestRetryDelay)
    }
}

/// What a server's host told of itself when it answered.
package struct ServerReach: Hashable, Sendable {
    package var hostId: HostID
    /// The home folder of its user, which the paths of a Location starting with `~/` start from there.
    package var home: URL
    /// The login shell of its user, which its shells run; `nil` when it does not tell.
    package var shell: String?
    /// The folder its Scratch agent starts new sessions in; `nil` when it does not tell.
    package var scratch: URL?
    /// The build of its host, whose binary is in `~/.drakkar-host/bin/<build>/` there; `nil` when not known.
    package var build: String?

    package init(hostId: HostID, home: URL, shell: String? = nil, scratch: URL? = nil, build: String? = nil) {
        self.hostId = hostId
        self.home = home
        self.shell = shell
        self.scratch = scratch
        self.build = build
    }
}
