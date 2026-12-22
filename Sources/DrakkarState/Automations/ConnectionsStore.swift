import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// The connections as the app sees them, read and changed through this Mac's engine.
///
/// Reads them again as the engine tells a change, whoever made it; values only go to the engine and never reach this
/// store's state, which knows of a secret only whether it is set. Without ``AutomationServices`` it stays empty and
/// refuses every change.
@Observable
package final class ConnectionsStore {
    /// How long a deleted connection's values stay in Keychain, for its Undo.
    package static let undoWindow = RemovedConnection.undoWindow

    /// Every connection of the file or of what was last allowed, by name, with why the file can't be read.
    package private(set) var snapshot = ConnectionsSnapshot()
    /// The agent that saved what the file holds, by connection, for those that saved it through Drakkar's tools.
    private(set) var authors: [String: AgentChangeAuthor] = [:]
    /// True while another part of the app asks to show Settings › Connections.
    package private(set) var isPageToShow = false
    /// The connection whose card the page opens on, as a notice's Open asks; `nil` for the page as it was.
    package private(set) var connectionToShow: String?
    /// The sign-ins of this Mac and of the servers to the MCP servers that ask for one.
    package let signIns: ConnectionSignInsStore
    package let listings: ConnectionListings
    package let callLog: ConnectionCallLog
    package let testing: ConnectionTester

    @ObservationIgnored weak var app: (any ConnectionsApp)?
    @ObservationIgnored let services: AutomationServices?
    @ObservationIgnored let adapters: AgentAdapterSet
    @ObservationIgnored let environment: [String: String]
    @ObservationIgnored private var following: Task<Void, Never>?
    /// When the Undo of each deleted connection whose Undo works ends, by name, as the engine told.
    @ObservationIgnored private var deleting: [String: Date] = [:]
    /// What the servers got as of the last read; a read that changes it syncs them.
    @ObservationIgnored private var lastSynced: SyncedPart?
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var applied = 0
    /// True once the files were read: until then no connection is known to be missing.
    private(set) var isRead = false

    static let log = DrakkarLog(.automations)

    /// Creates the store; nothing is read until ``start()``.
    init(services: AutomationServices?, adapters: AgentAdapterSet, environment: [String: String]) {
        self.services = services
        self.adapters = adapters
        self.environment = environment
        signIns = ConnectionSignInsStore(services: services)
        listings = ConnectionListings(services: services)
        callLog = ConnectionCallLog(services: services, signIns: signIns)
        testing = ConnectionTester(services: services, listings: listings, callLog: callLog, signIns: signIns)
        signIns.connections = self
        listings.list = self
        callLog.list = self
        testing.list = self
    }

    /// The connections of this Mac's engine; `nil` without automations.
    var book: HostConnectionBook? {
        guard services != nil, let client = app?.machines.thisMac.client else { return nil }
        return HostConnectionBook(client: client)
    }

    /// Runs a call of the engine, its refusal in the words the page shows.
    func calling<Value>(_ call: () async throws(HostError) -> Value) async throws(AutomationActionError)
        -> Value
    {
        do throws(HostError) {
            return try await call()
        } catch {
            throw .refused(reason: ErrorText.of(error))
        }
    }

    // MARK: - Reading

    /// The entry named `name`.
    package func entry(named name: String) -> ConnectionEntry? {
        snapshot.entry(named: name)
    }

    /// The plain secrets the agents of `target` start with, by variable, as ``MacConnectionsBook`` gives them.
    ///
    /// - Parameter target: The project, by root, or Scratch.
    /// - Returns: The values by variable.
    package func agentEnvironment(for target: ConnectionTarget) async -> [String: String] {
        await services?.connections.agentEnvironment(for: target, in: snapshot) ?? [:]
    }

    /// The plain secrets `automation` turned on in Tools, by variable, as a session that goes on from its run gets them;
    /// none of two that clash, and for one of a project none not bound to it.
    package func automationEnvironment(of automation: Automation) async -> [String: String] {
        guard let reads = services?.connections else { return [:] }
        let reach = ConnectionReach.project(automation.projectPath)
        let pick = ConnectionEnv.pick(names: automation.turnedOnSecrets.filter { snapshot.reaches($0, as: reach) })
        var environment: [String: String] = [:]
        for (variable, name) in pick.connections {
            guard let connection = snapshot.entry(named: name)?.allowed, connection.kind == .secret else { continue }
            do throws(ConnectionRefusal) {
                if let value = try await reads.values(of: connection)[connection.shortName] {
                    environment[variable] = value
                }
            } catch {
                Self.log.error("A secret stays out of a session", error: error)
            }
        }
        return environment
    }

    /// The agent whose save makes `entry` wait for Allow; `nil` when anything else changed it.
    package func author(of entry: ConnectionEntry) -> AgentChangeAuthor? {
        entry.change == nil ? nil : authors[entry.name]
    }

    // MARK: - Start and stop

    /// Reads the connections and starts following the engine's word on their changes; a server is only talked to when
    /// the user tests it (``ConnectionTester/test(_:)``) or an automation's Tools lists what it offers.
    func start() async {
        guard services != nil, following == nil, let client = app?.machines.thisMac.client else { return }
        let own = client.connectionID.uuidString
        let deliveries = client.follow([.connectionBook], afterLag: .fromSnapshots)
        following = Task { [weak self] in
            for await delivery in deliveries {
                await self?.take(delivery, own: own)
            }
        }
        await refresh()
    }

    /// Asks the app to show Settings › Connections, as a notice's link does.
    ///
    /// - Parameter connection: The connection whose card it opens on; `nil` for the page as it was.
    package func showPage(_ connection: String? = nil) {
        connectionToShow = connection
        isPageToShow = true
    }

    /// The UI opened Settings › Connections as ``isPageToShow`` asked.
    package func pageShown() {
        isPageToShow = false
        connectionToShow = nil
    }

    /// Stops following the engine, every listing and every test.
    func stop() {
        following?.cancel()
        following = nil
        listings.stop()
        testing.stop()
        signIns.stop()
    }

    /// Reads the connections again.
    package func refresh() async {
        guard let book else { return }
        reads += 1
        let current = reads
        let view: ConnectionBookView
        do throws(HostError) {
            view = try await book.view()
        } catch {
            Self.log.error("The connections were not read", error: error)
            return
        }
        // Only an older read gives way: whoever awaits this one acts on the snapshot right after, so it must hold
        // what they just wrote even while a newer read, such as an event's, is still under way.
        guard current > applied else { return }
        applied = current
        let read = view.snapshot
        let synced = SyncedPart(read)
        snapshot = read
        if view.authors != authors { authors = view.authors }
        isRead = true
        if synced != lastSynced {
            lastSynced = synced
            app?.connectionsSync?.connectionsChanged()
        }
    }

    /// What of the files the servers that sync connections get: the allowed versions and the bindings.
    private struct SyncedPart: Equatable {
        var allowed: [Connection]
        var bindings: ConnectionBindings

        init(_ snapshot: ConnectionsSnapshot) {
            allowed = snapshot.entries.compactMap(\.allowed)
            bindings = snapshot.bindings
        }
    }

    /// Takes what the engine tells of the connections: a change by another client or an agent is read again, its new
    /// names followed first, and a delete offers its Undo in a notice; this store's own changes it already took.
    private func take(_ delivery: EventDelivery, own: String) async {
        switch delivery {
        case .snapshot(_, let snapshots):
            let state = snapshots.first { $0.topic == .connectionBook }
                .flatMap { try? $0.payload.decode(ConnectionBookSnapshot.self) }
            deleting = Dictionary((state?.deleting ?? []).map { ($0.name, $0.until.date) }) { first, _ in first }
            await refresh()
        case .event(let event):
            switch event.body {
            case .connectionsChanged(let change):
                guard change.origin != own else { return }
                guard !change.renames.isEmpty else { return await refresh() }
                // The servers get the new names before the read that holds them syncs them, or their sign-ins go.
                app?.connectionsSync?.renamesStarting()
                app?.connectionsSync?.renamesEnded(change.renames)
                await apply(change.renames)
            case .connectionDeleted(let deletion):
                deleting[event.key] = deletion.until.date
                guard deletion.origin != own else { return }
                let stopped = users(of: event.key).map(\.name)
                forgetDeleted(event.key)
                await refresh()
                tellDeleted(event.key, stopped: stopped, until: deletion.until.date)
            case .connectionDeleteEnded(let end):
                deleting[event.key] = nil
                if end.undone { await refresh() }
            default:
                break
            }
        }
    }

    // MARK: - Changing

    /// Saves what the user wrote in the form; nothing is tested until the user asks.
    ///
    /// - Parameters:
    ///   - connection: The settings, under the name they are saved as.
    ///   - shown: What the form showed for that name, `nil` when it adds a new one.
    /// - Returns: Whether it runs now, or the file had changed outside the form and it waits for Allow.
    /// - Throws: `AutomationActionError`.
    @discardableResult
    package func save(
        _ connection: Connection,
        replacing shown: Connection?
    ) async throws(AutomationActionError) -> ConnectionSaveResult {
        guard let book else { throw .noSuchAutomation }
        let result = try await calling { () async throws(HostError) in try await book.save(connection, replacing: shown)
        }
        await refresh()
        return result
    }

    /// Keeps the path of an SSH connection's key on a server, or takes it away: only that server gets it.
    ///
    /// - Parameters:
    ///   - path: The key's path there; `nil` takes it away.
    ///   - host: The server's host id.
    ///   - name: The connection.
    /// - Throws: `AutomationActionError`.
    package func setMachineKey(_ path: String?, on host: String, of name: String) async throws(AutomationActionError) {
        guard let shown = entry(named: name)?.current, case .ssh(var server) = shown.kind else {
            throw .refused(reason: "\(name) isn't an SSH connection any more.")
        }
        if let path, !SSHServer.isKeyPath(path) {
            throw .refused(reason: "This key file can't be used. Write its whole path there, from / or ~/.")
        }
        server.machineKeys[host] = path
        var changed = shown
        changed.kind = .ssh(server)
        try await save(changed, replacing: shown)
    }

    /// Marks the environment of an MCP or SSH connection's server; a plain secret has none.
    ///
    /// - Parameters:
    ///   - environment: The environment, `nil` for none.
    ///   - name: The connection.
    /// - Throws: `AutomationActionError`.
    package func setEnvironment(_ environment: ServerEnvironment?, of name: String) async throws(AutomationActionError)
    {
        guard let shown = entry(named: name)?.current, shown.kind != .secret else {
            throw .refused(reason: "\(name) is a plain secret: it has no environment.")
        }
        var changed = shown
        changed.environment = environment
        guard changed != shown else { return }
        try await save(changed, replacing: shown)
    }

    /// Allows the version the user was shown, if it is still what the file holds, and tests it when a sign-in may serve
    /// it (``ConnectionTester/testIfSignInServes(_:)``).
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - shown: What the yellow block showed; `nil` for a connection that left the file.
    /// - Throws: `AutomationActionError.refused` when the file changed since.
    package func allow(_ name: String, shown: Connection?) async throws(AutomationActionError) {
        guard let book else { throw .noSuchAutomation }
        do throws(HostError) {
            try await book.allow(name, shown: shown)
        } catch {
            await refresh()
            throw .refused(reason: ErrorText.of(error))
        }
        await refresh()
        testing.testIfSignInServes(name)
    }

    /// Deletes a connection, offering Undo; its values stay in Keychain for as long as that works.
    ///
    /// - Parameter name: The connection.
    /// - Returns: The automations it stopped, by name.
    /// - Throws: `AutomationActionError`.
    @discardableResult
    package func delete(_ name: String) async throws(AutomationActionError) -> [String] {
        guard let book, entry(named: name) != nil else { throw .noSuchAutomation }
        let stopped = users(of: name).map(\.name)
        let until = try await calling { () async throws(HostError) in try await book.delete(name) }
        deleting[name] = until
        forgetDeleted(name)
        await refresh()
        tellDeleted(name, stopped: stopped, until: until)
        return stopped
    }

    /// Forgets what goes by the name of a deleted connection: a listing or a test under way would write the status of
    /// a name that is gone.
    private func forgetDeleted(_ name: String) {
        listings.forget(name)
        testing.deleted(name)
        callLog.forget(name)
        signIns.forget(name)
    }

    /// Offers the Undo of a deleted connection in a notice, which comes where the user is: an agent deletes one with
    /// Settings closed.
    private func tellDeleted(_ name: String, stopped: [String], until: Date) {
        guard let app else { return }
        app.noticeCenter.post(
            .automation(.connectionDeleted(name: name, stopped: stopped)),
            category: nil,
            in: app.settingsOrAppNoticeWindow,
            actionsLastUntil: app.noticeCenter.now + .seconds(max(0, until.timeIntervalSinceNow))
        )
    }

    /// True while the Undo of a deleted connection works.
    package func canUndoDelete(_ name: String) -> Bool {
        deleting[name] != nil
    }

    /// Undo of ``delete(_:)``: what was allowed comes back allowed, what waited for Allow goes on waiting.
    ///
    /// - Parameter name: The connection.
    /// - Throws: `AutomationActionError`; a name taken in the meantime changes nothing.
    package func undoDelete(_ name: String) async throws(AutomationActionError) {
        guard let book, deleting[name] != nil else { throw .noSuchAutomation }
        deleting[name] = nil
        do throws(HostError) {
            try await book.undoDelete(name)
        } catch {
            await refresh()
            throw .refused(reason: ErrorText.of(error))
        }
        await refresh()
        await signIns.readThisMac([name], tellsExpiry: false)
    }

    /// Renames a connection with its values, keeping whether it was allowed.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - newName: Its new full name; one in another folder moves it there.
    ///   - whenRenamed: Runs as the list first holds the new name, before the automations that use it follow.
    /// - Throws: `AutomationActionError`, such as a name that's taken.
    package func rename(
        _ name: String,
        to newName: String,
        whenRenamed: () -> Void = {}
    ) async throws(AutomationActionError) {
        _ = try await relocate(
            whenRenamed: { _ in whenRenamed() },
            { book async throws(HostError) in try await book.rename(name, to: newName) }
        )
    }

    /// Makes what goes by a connection's name follow the new names a change gave.
    ///
    /// - Parameters:
    ///   - renames: The new names.
    ///   - whenRenamed: Runs as the list first holds the new names, before the automations that use them follow.
    func apply(_ renames: [ConnectionRename], whenRenamed: () -> Void = {}) async {
        for rename in renames {
            testing.rename(rename.from, to: rename.to)
            listings.rename(rename.from, to: rename.to)
            callLog.rename(rename.from, to: rename.to)
        }
        signIns.renamed(renames)
        await refresh()
        whenRenamed()
        await followRenames(renames)
    }
}

@MainActor
protocol ConnectionList: AnyObject {
    var snapshot: ConnectionsSnapshot { get }
    /// The connections of this Mac's engine; `nil` without automations.
    var book: HostConnectionBook? { get }
    func entry(named name: String) -> ConnectionEntry?
    func tellFailedCall(of name: String, _ failure: ConnectionFailure)
}

extension ConnectionsStore: ConnectionList {
    func tellFailedCall(of name: String, _ failure: ConnectionFailure) {
        app?.noticeCenter.post(
            .automation(.callFailed(connection: name, reason: failure.short)),
            category: .app,
            in: app?.settingsOrAppNoticeWindow
        )
    }
}
