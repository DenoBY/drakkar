import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// A machine that signs in to connections' MCP servers on its own.
package enum SignInMachine: Hashable, Sendable {
    case thisMac
    /// A server that syncs connections, by its name.
    case server(String)

    /// The machine as its row names it: `This Mac`, `dev-1`.
    package var name: String {
        switch self {
        case .thisMac: "This Mac"
        case .server(let name): name
        }
    }
}

/// One machine's sign-in to the MCP server of one connection.
package struct ConnectionSignInKey: Hashable, Sendable {
    /// The connection's full name.
    package var connection: String
    package var machine: SignInMachine

    package init(connection: String, machine: SignInMachine) {
        self.connection = connection
        self.machine = machine
    }

    /// The words of a sign-in that expired, with the automations of this Mac that use the connection, by name.
    package func expiryWords(users: [String]) -> (title: String, detail: String) {
        let name = ConnectionName.shown(connection)
        switch machine {
        case .thisMac:
            let who = users.isEmpty ? "Agents" : users.joined(separator: ", ")
            return ("\(name): sign-in expired", "\(who) can't reach it until you sign in again.")
        case .server(let server):
            return (
                "\(name): sign-in expired on \(server)",
                "Automations there can't reach it until you sign in again."
            )
        }
    }
}

/// Where a machine stands with a connection's sign-in, as its row in SIGN-IN says it.
package enum ConnectionSignInRowState: Hashable, Sendable {
    case notSignedIn
    /// Signing in: the browser shows the server's page at `browser`; `nil` until it opens, and while another
    /// machine's sign-in goes first.
    case waiting(browser: URL?)
    case signedIn(at: Date)
    /// The server stopped taking the sign-in: only a new one helps.
    case expired
    /// The server does not answer; what it keeps stays there.
    case offline
}

/// What the link of a row of SIGN-IN does.
package enum ConnectionSignInAction: Hashable, Sendable {
    /// Opens the browser at once, or after the sign-in under way.
    case signIn
    /// Stops waiting for the browser.
    case cancel
    /// Signs the machine out without asking: a new sign-in is two clicks away.
    case signOut
}

/// Why a machine's sign-in or Sign out did not go through, in words for the box under its row.
package struct ConnectionSignInFailure: Error, Hashable, Sendable {
    package var why: String
    package var fix: String

    package init(why: String, fix: String) {
        self.why = why
        self.fix = fix
    }
}

/// A row of SIGN-IN in a connection's card.
package struct ConnectionSignInRow: Hashable, Sendable {
    package var machine: SignInMachine
    package var state: ConnectionSignInRowState
    /// The row's link; `nil` for a server that does not answer.
    package var action: ConnectionSignInAction?
    /// False while another sign-in waits for the browser: one at a time, so the tokens go to the machine meant.
    package var isActionEnabled: Bool
    /// The box under the row: why this machine's last sign-in or Sign out failed.
    package var failure: ConnectionSignInFailure?

    package init(
        machine: SignInMachine,
        state: ConnectionSignInRowState,
        action: ConnectionSignInAction?,
        isActionEnabled: Bool,
        failure: ConnectionSignInFailure? = nil
    ) {
        self.machine = machine
        self.state = state
        self.action = action
        self.isActionEnabled = isActionEnabled
        self.failure = failure
    }
}

/// The sign-ins of this Mac and of each server that syncs connections to the MCP servers of connections, which no key
/// in their config serves: each machine signs in on its own, in the browser on this Mac, one at a time.
///
/// This Mac's sign-ins are read from Keychain as Settings opens (``refresh()``) and when a call or a test meets a
/// server that asks for a sign-in; a server's come with the `connections` topic. A sign-in that expires is told once
/// per machine and stays a problem of the bell until a new one.
@Observable
package final class ConnectionSignInsStore {
    /// Where this Mac stands with each connection's server as last read, by connection; none for one it never signed
    /// in to.
    private(set) var thisMac: [String: MCPSignInStatus] = [:]
    /// What each server told of its own sign-ins, by server and connection; kept while it does not answer.
    private(set) var servers: [String: [String: ConnectionSignInState]] = [:]
    /// The sign-ins asked for, with the page the browser shows once it does; the first one goes, the rest wait.
    private var waiting: [ConnectionSignInKey: Waiting] = [:]
    /// Why the last sign-in or Sign out of a machine failed, until the next one.
    private var failures: [ConnectionSignInKey: ConnectionSignInFailure] = [:]

    @ObservationIgnored weak var connections: ConnectionsStore?
    @ObservationIgnored private let services: AutomationServices?
    @ObservationIgnored private var attempts: [ConnectionSignInKey: Attempt] = [:]
    /// The last sign-in asked for: the next one waits for it.
    @ObservationIgnored private var queue: Task<Void, Never>?
    /// The expired sign-ins seen, told or not: each is told once until it is not expired any more.
    @ObservationIgnored private var expiredSeen: Set<ConnectionSignInKey> = []

    private struct Waiting: Hashable {
        var page: URL?
    }

    private struct Attempt {
        var id: UUID
        var task: Task<Void, Never>
    }

    private static let log = DrakkarLog(.automations)

    init(services: AutomationServices?) {
        self.services = services
    }

    private var app: (any ConnectionsApp)? { connections?.app }

    // MARK: - Reading

    /// The MCP server of the allowed config of `entry` when a sign-in serves it: an HTTP one whose config sends no
    /// key of its own.
    static func signInServer(of entry: ConnectionEntry?) -> MCPHTTPServer? {
        guard case .mcpHTTP(let server)? = entry?.allowed?.kind, !server.sendsKey else { return nil }
        return server
    }

    /// Whether the card of the connection `name` shows SIGN-IN: its server asked for a sign-in, or a machine keeps
    /// one.
    package func showsGroup(of name: String) -> Bool {
        guard let connections, Self.signInServer(of: connections.entry(named: name)) != nil else { return false }
        if thisMac[name] != nil || servers.values.contains(where: { $0[name] != nil }) { return true }
        let isOwn = { (key: ConnectionSignInKey) in key.connection == name }
        if waiting.keys.contains(where: isOwn) || failures.keys.contains(where: isOwn) { return true }
        if case .failed(let failure) = connections.testing.states[name], failure.cause == .needsSignIn { return true }
        return connections.callLog.failed[name]?.failure?.cause == .needsSignIn
            || connections.listings.statuses[name] == .needsSignIn
    }

    /// The rows of SIGN-IN of the connection `name`: This Mac, then each server that syncs connections and gets it.
    package func rows(of name: String) -> [ConnectionSignInRow] {
        let busy = !waiting.isEmpty
        let mac = ConnectionSignInKey(connection: name, machine: .thisMac)
        var rows = [row(mac, status: thisMac[name], isOnline: true, busy: busy)]
        for server in app?.machines.servers ?? [] where server.syncConnections && !isLeftOut(name, on: server.name) {
            let key = ConnectionSignInKey(connection: name, machine: .server(server.name))
            let status = servers[server.name]?[name]?.status
            rows.append(row(key, status: status, isOnline: client(of: server.name) != nil, busy: busy))
        }
        return rows
    }

    private func row(_ key: ConnectionSignInKey, status: MCPSignInStatus?, isOnline: Bool, busy: Bool)
        -> ConnectionSignInRow
    {
        var row = ConnectionSignInRow(
            machine: key.machine,
            state: .notSignedIn,
            action: .signIn,
            isActionEnabled: !busy,
            failure: failures[key]
        )
        if let wait = waiting[key] {
            row.state = .waiting(browser: wait.page)
            row.action = .cancel
            row.isActionEnabled = true
        } else if !isOnline {
            row.state = .offline
            row.action = nil
        } else if case .signedIn(let at)? = status {
            row.state = .signedIn(at: at)
            row.action = .signOut
            row.isActionEnabled = true
        } else if status == .expired {
            row.state = .expired
        }
        return row
    }

    /// Whether the list marks the connection `name` `needs sign-in`: a machine that answers has not signed in, waits
    /// for the browser or saw its sign-in expire.
    package func needsSignIn(_ name: String) -> Bool {
        guard showsGroup(of: name) else { return false }
        return rows(of: name).contains { row in
            switch row.state {
            case .notSignedIn, .expired, .waiting: true
            case .signedIn, .offline: false
            }
        }
    }

    /// Whether a machine that answers is signed in to the server of `name`: until one is, its tools wait for a sign-in.
    package func isSignedInAnywhere(_ name: String) -> Bool {
        rows(of: name).contains { if case .signedIn = $0.state { true } else { false } }
    }

    /// True while a sign-in waits for the browser.
    package var isSigningIn: Bool {
        !waiting.isEmpty
    }

    /// The expired sign-ins of this Mac and of the servers that answer, each a problem of the bell until a new one.
    var expired: [ConnectionSignInKey] {
        guard let connections else { return [] }
        var keys = thisMac.keys.sorted().filter { name in
            thisMac[name] == .expired && Self.signInServer(of: connections.entry(named: name)) != nil
        }
        .map { ConnectionSignInKey(connection: $0, machine: .thisMac) }
        for server in app?.machines.servers ?? [] where server.syncConnections && client(of: server.name) != nil {
            let kept = servers[server.name] ?? [:]
            for name in kept.keys.sorted() where kept[name]?.status == .expired && connections.entry(named: name) != nil
            {
                keys.append(ConnectionSignInKey(connection: name, machine: .server(server.name)))
            }
        }
        return keys
    }

    /// Whether a machine's sign-in to the server of `name` expired: its notice tells what a failed call would.
    func isExpired(_ name: String) -> Bool {
        thisMac[name] == .expired || servers.values.contains { $0[name]?.status == .expired }
    }

    /// The automations of this Mac that use the connection, which its sign-in's expiry stops, by name.
    package func users(of key: ConnectionSignInKey) -> [String] {
        key.machine == .thisMac ? connections?.macAutomations(using: key.connection) ?? [] : []
    }

    /// Reads again this Mac's sign-ins to every server a sign-in serves, and the sign-ins of each server that answers,
    /// as Settings opens.
    package func refresh() async {
        guard let connections else { return }
        let names = connections.snapshot.entries.map(\.name).filter {
            Self.signInServer(of: connections.entry(named: $0)) != nil
        }
        await readThisMac(names, tellsExpiry: false)
        for server in app?.machines.servers ?? [] where server.syncConnections {
            guard let client = client(of: server.name) else { continue }
            do throws(HostError) {
                let states = try await HostConnections(client: client).signIns()
                // Re-check after await: a server renamed or gone since keeps what it had.
                guard self.client(of: server.name) === client else { continue }
                take(.all(states), from: server.name)
            } catch {
                Self.log.error("A server's sign-ins were not read", error: error, context: server.name)
            }
        }
    }

    /// Reads this Mac's sign-ins to the servers of `names` from Keychain.
    ///
    /// - Parameters:
    ///   - names: The connections.
    ///   - tellsExpiry: Whether a sign-in found expired anew is told: a call just failed on it.
    func readThisMac(_ names: [String], tellsExpiry: Bool) async {
        guard let services else { return }
        for name in names {
            guard Self.signInServer(of: connections?.entry(named: name)) != nil else { continue }
            let record: MCPSignIn?
            do throws(KeychainError) {
                record = try await services.signIns.record(of: name)
            } catch {
                Self.log.error("A sign-in was not read", error: error, context: name)
                continue
            }
            // Re-check after await: the connection may have gone or changed its server.
            guard let server = Self.signInServer(of: connections?.entry(named: name)) else { continue }
            let status = record?.status(serverURL: server.url)
            let key = ConnectionSignInKey(connection: name, machine: .thisMac)
            if thisMac[name] != status { thisMac[name] = status }
            note(status, of: key, tellsExpiry: tellsExpiry)
        }
    }

    /// Takes what a server's host told of its sign-ins.
    ///
    /// - Parameters:
    ///   - news: Every sign-in it keeps, as it is followed anew, or one that changed.
    ///   - server: The server's name.
    func take(_ news: ConnectionSignInNews, from server: String) {
        switch news {
        case .all(let states):
            let known = servers[server] ?? [:]
            var kept: [String: ConnectionSignInState] = [:]
            for state in states { kept[state.connection] = state }
            if known != kept { servers[server] = kept }
            for name in Set(known.keys).union(kept.keys).sorted() {
                // Expired while this Mac did not follow it: told as if it had; seen first now, only shown.
                let key = ConnectionSignInKey(connection: name, machine: .server(server))
                note(kept[name]?.status, of: key, tellsExpiry: known[name] != nil)
            }
        case .changed(let state):
            let keeps = state != .none(of: state.connection)
            if servers[server]?[state.connection] != (keeps ? state : nil) {
                servers[server, default: [:]][state.connection] = keeps ? state : nil
            }
            let key = ConnectionSignInKey(connection: state.connection, machine: .server(server))
            note(keeps ? state.status : nil, of: key, tellsExpiry: true)
        }
    }

    private func note(_ status: MCPSignInStatus?, of key: ConnectionSignInKey, tellsExpiry: Bool) {
        guard status == .expired else {
            expiredSeen.remove(key)
            return
        }
        guard expiredSeen.insert(key).inserted, tellsExpiry else { return }
        tell(key)
    }

    private func tell(_ key: ConnectionSignInKey) {
        guard let app, connections?.entry(named: key.connection) != nil else { return }
        app.noticeCenter.post(
            .automation(.signInExpired(key, users: users(of: key))),
            category: .app,
            in: app.settingsOrAppNoticeWindow
        )
    }

    // MARK: - Sign in and out

    /// Signs `machine` in to the server of the connection in the browser on this Mac.
    ///
    /// Starts once the sign-in under way, if any, ends: a server gets the tokens and renews them itself. This Mac's
    /// test runs again after.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - machine: The machine it is for.
    package func signIn(_ connection: String, on machine: SignInMachine) {
        let key = ConnectionSignInKey(connection: connection, machine: machine)
        guard let services, attempts[key] == nil else { return }
        failures[key] = nil
        waiting[key] = Waiting()
        let id = UUID()
        let before = queue
        let task = Task { [weak self] in
            await before?.value
            guard !Task.isCancelled else { return }
            await self?.run(key, id: id, services: services)
        }
        attempts[key] = Attempt(id: id, task: task)
        queue = task
    }

    /// Stops a sign-in waiting for the browser, or for its turn: nothing changes, and no box says so.
    package func cancelSignIn(_ connection: String, on machine: SignInMachine) {
        let key = ConnectionSignInKey(connection: connection, machine: machine)
        guard let attempt = attempts.removeValue(forKey: key) else { return }
        attempt.task.cancel()
        waiting[key] = nil
    }

    /// Signs `machine` out of the server of the connection: the server is asked to revoke the grant, the tokens go and
    /// the client stays for the next sign-in.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - machine: The machine.
    package func signOut(_ connection: String, on machine: SignInMachine) async {
        guard let services else { return }
        let key = ConnectionSignInKey(connection: connection, machine: machine)
        failures[key] = nil
        switch machine {
        case .thisMac:
            do throws(KeychainError) {
                try await services.signIns.signOut(connection)
            } catch {
                failures[key] = ConnectionSignInFailure(why: "Keychain kept the sign-in.", fix: ErrorText.of(error))
                return
            }
            if thisMac[connection] != nil { thisMac[connection] = .signedOut }
            note(.signedOut, of: key, tellsExpiry: false)
        case .server(let name):
            guard let client = client(of: name) else {
                failures[key] = Self.unanswered(name)
                return
            }
            do throws(HostError) {
                try await HostConnections(client: client).deleteSignIn(of: connection)
            } catch {
                Self.log.error("A server was not signed out", error: error, context: name)
                failures[key] = ConnectionSignInFailure(
                    why: "\(name) didn't sign out.",
                    fix: "Check that \(name) is online, then sign out again."
                )
                return
            }
            if var state = servers[name]?[connection] {
                state.status = .signedOut
                take(.changed(state), from: name)
            }
        }
    }

    private func run(_ key: ConnectionSignInKey, id: UUID, services: AutomationServices) async {
        do throws(ConnectionSignInFailure) {
            let server = try await server(of: key.connection, services: services)
            switch key.machine {
            case .thisMac:
                let record = try await signIn(key, server: server, place: .thisMac, id: id, services: services)
                guard end(key, id: id) else { return }
                let status = record.status(serverURL: server.url)
                thisMac[key.connection] = status
                note(status, of: key, tellsExpiry: false)
                connections?.testing.test(key.connection)
            case .server(let name):
                try await signIn(key, onServer: name, server: server, id: id, services: services)
            }
        } catch {
            guard end(key, id: id) else { return }
            failures[key] = error
        }
    }

    private func signIn(
        _ key: ConnectionSignInKey,
        onServer name: String,
        server: MCPHTTPServer,
        id: UUID,
        services: AutomationServices
    ) async throws(ConnectionSignInFailure) {
        guard client(of: name) != nil else { throw Self.unanswered(name) }
        let previous = servers[name]?[key.connection]?.client
        let place = MCPSignInPlace.server(name: name, previous: previous)
        let record: MCPSignIn
        do throws(ConnectionSignInFailure) {
            record = try await signIn(key, server: server, place: place, id: id, services: services)
        } catch {
            if let previous, services.signIns.wasForgotten(previous) {
                tellForgotten(previous, of: key.connection, to: name)
            }
            throw error
        }
        // Re-check after await: the server may have stopped answering while the browser was open.
        guard attempts[key]?.id == id else { return }
        guard let client = client(of: name) else { throw Self.unanswered(name) }
        do throws(HostError) {
            try await HostConnections(client: client).putSignIn(record, of: key.connection)
        } catch {
            Self.log.error("A server did not keep its sign-in", error: error, context: name)
            throw Self.unanswered(name)
        }
        guard end(key, id: id) else { return }
        take(
            .changed(ConnectionSignInState(connection: key.connection, record: record, serverURL: server.url)),
            from: name
        )
    }

    /// Not waited for: a host too old for the call, or one that went away, must not hold up the sign-in.
    private func tellForgotten(_ client: MCPOAuthClient, of connection: String, to server: String) {
        guard let host = self.client(of: server) else { return }
        Task {
            do throws(HostError) {
                try await HostConnections(client: host).noteClientUnknown(client.clientId, of: connection)
            } catch {
                Self.log.error("A server did not mark its client as unknown", error: error, context: server)
            }
        }
    }

    /// Ends the attempt `id` of `key`: false when it was cancelled or another took its place.
    private func end(_ key: ConnectionSignInKey, id: UUID) -> Bool {
        guard attempts[key]?.id == id else { return false }
        attempts[key] = nil
        waiting[key] = nil
        return true
    }

    private func signIn(
        _ key: ConnectionSignInKey,
        server: MCPHTTPServer,
        place: MCPSignInPlace,
        id: UUID,
        services: AutomationServices
    ) async throws(ConnectionSignInFailure) -> MCPSignIn {
        let progress: @Sendable (MCPSignInStep) -> Void = { [weak self] step in
            guard case .waitingForBrowser(let page) = step else { return }
            Task { @MainActor in self?.show(page, of: key, id: id) }
        }
        do throws(MCPSignInError) {
            return try await services.signIns.signIn(
                key.connection,
                server: server,
                for: place,
                open: services.openInBrowser,
                progress: progress
            )
        } catch {
            throw ConnectionSignInFailure(why: error.why, fix: error.fix)
        }
    }

    private func show(_ page: URL, of key: ConnectionSignInKey, id: UUID) {
        guard attempts[key]?.id == id, waiting[key] != nil else { return }
        waiting[key] = Waiting(page: page)
    }

    /// The connection's server with its values in: the headers of its config go with the first request.
    private func server(of name: String, services: AutomationServices) async throws(ConnectionSignInFailure)
        -> MCPHTTPServer
    {
        let resolved: ResolvedConnection
        do throws(ConnectionRefusal) {
            resolved = try await services.connections.resolved(named: name)
        } catch {
            throw ConnectionSignInFailure(why: ErrorText.of(error), fix: "Sign in again once it is fixed.")
        }
        guard case .mcpHTTP(let server) = resolved.connection.kind else {
            throw ConnectionSignInFailure(
                why: "\(ConnectionName.shown(name)) isn't an MCP server over HTTP any more.",
                fix: "Nothing to sign in to."
            )
        }
        return server
    }

    private static func unanswered(_ server: String) -> ConnectionSignInFailure {
        ConnectionSignInFailure(
            why: "\(server) didn't answer.",
            fix: "Sign in again once \(server) is online."
        )
    }

    // MARK: - Following

    /// Takes the sign-ins of renamed connections to their new names; one under way stops.
    func renamed(_ renames: [ConnectionRename]) {
        for rename in renames where rename.from != rename.to {
            for key in attempts.keys where key.connection == rename.from {
                cancelSignIn(key.connection, on: key.machine)
            }
            if let status = thisMac.removeValue(forKey: rename.from) { thisMac[rename.to] = status }
            for server in servers.keys {
                guard var state = servers[server]?.removeValue(forKey: rename.from) else { continue }
                state.connection = rename.to
                servers[server]?[rename.to] = state
            }
            failures = Self.renaming(failures, rename)
            expiredSeen = Set(expiredSeen.map { $0.connection == rename.from ? Self.key($0, to: rename.to) : $0 })
        }
    }

    private static func renaming(
        _ failures: [ConnectionSignInKey: ConnectionSignInFailure],
        _ rename: ConnectionRename
    ) -> [ConnectionSignInKey: ConnectionSignInFailure] {
        Dictionary(
            failures.map { ($0.key.connection == rename.from ? key($0.key, to: rename.to) : $0.key, $0.value) },
            uniquingKeysWith: { _, last in last }
        )
    }

    private static func key(_ key: ConnectionSignInKey, to connection: String) -> ConnectionSignInKey {
        ConnectionSignInKey(connection: connection, machine: key.machine)
    }

    /// Forgets this Mac's sign-in to the server of a deleted connection: Keychain lets it go with the connection's
    /// values; one under way stops.
    func forget(_ name: String) {
        for key in attempts.keys where key.connection == name { cancelSignIn(key.connection, on: key.machine) }
        thisMac[name] = nil
        failures = failures.filter { $0.key.connection != name }
        expiredSeen = expiredSeen.filter { $0.connection != name }
    }

    /// The server named `old` is named `new` now: its sign-ins and their rows follow it.
    func serverRenamed(_ old: String, to new: String) {
        for key in attempts.keys where key.machine == .server(old) { cancelSignIn(key.connection, on: key.machine) }
        if let kept = servers.removeValue(forKey: old) { servers[new] = kept }
        failures = failures.filter { $0.key.machine != .server(old) }
        expiredSeen = Set(
            expiredSeen.map { seen in
                guard seen.machine == .server(old) else { return seen }
                return ConnectionSignInKey(connection: seen.connection, machine: .server(new))
            }
        )
    }

    /// Stops every sign-in, before the app quits.
    func stop() {
        for key in attempts.keys { cancelSignIn(key.connection, on: key.machine) }
        queue = nil
    }

    // MARK: - Machines

    /// The client of the server `name` while its host answers as the one it saved.
    private func client(of name: String) -> HostClient? {
        guard let machines = app?.machines, let saved = machines.server(named: name)?.hostId,
            machines.reached[name]?.hostId.rawValue == saved, let client = machines.link(of: name)?.client
        else { return nil }
        return client
    }

    /// Whether the server `name` does not get the connection, as none of its projects has a place there.
    private func isLeftOut(_ connection: String, on name: String) -> Bool {
        app?.connectionsSync?.leftOut[name]?.contains { $0.connection == connection } ?? false
    }
}
