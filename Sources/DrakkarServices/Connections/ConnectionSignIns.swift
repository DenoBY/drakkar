import DrakkarCore
import DrakkarModel
import Foundation
import Synchronization

/// Which machine a sign-in is for: its tokens go to this Mac's Keychain, or back to the caller for a server.
package enum MCPSignInPlace: Sendable, Hashable {
    case thisMac
    /// A server, by the name it registers under, with the client its record names, which it signs in with again.
    case server(name: String, previous: MCPOAuthClient?)
}

/// How far a sign-in got.
package enum MCPSignInStep: Sendable, Hashable {
    /// Reading what the servers say of themselves.
    case discovering
    /// Registering Drakkar with the authorization server.
    case registering
    /// The browser shows the server's page at this address.
    case waitingForBrowser(URL)
    /// Exchanging what the browser brought back for tokens.
    case finishing
}

/// What the app does with sign-ins to MCP servers: this Mac's records, signing in for a machine and Sign out.
package protocol MCPSignInService: Sendable {
    /// Reads this Mac's record of the connection, `nil` when it never signed in.
    ///
    /// - Throws: `KeychainError`.
    func record(of connection: String) async throws(KeychainError) -> MCPSignIn?

    /// Signs in to the connection's server in the browser, for `place`.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - server: Its server, values in.
    ///   - place: Which machine it is for.
    ///   - open: Opens the address in the browser, `false` when it could not.
    ///   - progress: Told of each step.
    /// - Returns: The record, signed in.
    /// - Throws: `MCPSignInError`; `.cancelled` when the task was.
    func signIn(
        _ connection: String,
        server: MCPHTTPServer,
        for place: MCPSignInPlace,
        open: @escaping @Sendable (URL) async -> Bool,
        progress: @escaping @Sendable (MCPSignInStep) -> Void
    ) async throws(MCPSignInError) -> MCPSignIn

    /// Signs this Mac out of the connection's server.
    ///
    /// - Throws: `KeychainError`, when the tokens could not go.
    func signOut(_ connection: String) async throws(KeychainError)
}

/// The sign-ins of this Mac to MCP HTTP servers (OAuth 2.1, as MCP's authorization asks): signing in in the browser,
/// the token of each call, renewal and Sign out.
///
/// A record is kept in Keychain beside the connection's secrets (``ConnectionSecrets/signIn(of:)``) and is changed only
/// under its connection's lock (``MCPSignInLock``), which every process of Drakkar takes.
package struct ConnectionSignIns: Sendable {
    /// How long the browser has to come back.
    package static let browserLimit = Duration.seconds(300)
    /// How long Sign out waits for the server to revoke the grant.
    static let revocationLimit = Duration.seconds(10)

    private static let log = DrakkarLog(.automations)

    private let secrets: ConnectionSecrets
    private let lock: MCPSignInLock
    private let renames = RenameCounts()
    private let http: MCPOAuthHTTP
    private let browserLimit: Duration
    private let now: @Sendable () -> Date

    /// Makes the sign-ins of the connections whose values `secrets` keeps.
    ///
    /// - Parameters:
    ///   - secrets: The values in Keychain.
    ///   - folder: Drakkar's Application Support folder, where the locks are.
    ///   - browserLimit: How long the browser has to come back.
    ///   - now: The time.
    package init(
        secrets: ConnectionSecrets,
        folder: AppSupportFolder,
        browserLimit: Duration = Self.browserLimit,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.secrets = secrets
        lock = MCPSignInLock(folder: folder)
        http = MCPOAuthHTTP()
        self.browserLimit = browserLimit
        self.now = now
    }

    /// The name this Mac registers under, which the user sees among their apps at the server.
    package static var thisMacName: String {
        Host.current().localizedName ?? "Mac"
    }

    // MARK: - State

    /// Reads this Mac's record of the connection, `nil` when it never signed in.
    ///
    /// - Throws: `KeychainError`.
    package func record(of connection: String) async throws(KeychainError) -> MCPSignIn? {
        try await secrets.signIn(of: connection)
    }

    /// Reads where this Mac stands with the connection's server at `serverURL`.
    ///
    /// - Throws: `KeychainError`.
    package func status(of connection: String, serverURL: String) async throws(KeychainError) -> MCPSignInStatus {
        try await record(of: connection)?.status(serverURL: serverURL) ?? .signedOut
    }

    /// Takes the sign-in locks of `connections` for a change that moves their records, such as a rename; the caller
    /// releases them. `nil` when the task was cancelled or a lock was not had in time.
    ///
    /// A name no lock file can have, as an older version may have saved, needs none: no renewal of it runs.
    func lock(_ connections: [String]) async -> MCPSignInLock.Held? {
        await lock.take(connections.filter(SyncedConnection.isValidName))
    }

    /// Notes that `connections` lost their names, under their locks: a sign-in to one that began before writes
    /// nothing, as its record would stay under a name no connection has.
    func noteRenamed(_ connections: [String]) {
        renames.note(connections)
    }

    // MARK: - Calls

    /// Returns the `Authorization` of a call to the connection's server, renewing the tokens first when they are about
    /// to expire.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - serverURL: Its server's address, which the record must be for.
    /// - Returns: The value, `nil` when this Mac is not signed in to that server.
    /// - Throws: `KeychainError`.
    package func authorization(for connection: String, serverURL: String) async throws(KeychainError) -> String? {
        guard let record = try await secrets.signIn(of: connection),
            case .signedIn = record.status(serverURL: serverURL)
        else { return nil }
        guard record.needsRefresh(at: now()) else { return record.authorization }
        return try await renew(connection, serverURL: serverURL, rejected: nil)
    }

    /// Returns the `Authorization` of a call after the server refused `rejected`: the one another process renewed it
    /// to meanwhile, or renewed now.
    ///
    /// - Returns: The value, `nil` when there is nothing to try again with.
    /// - Throws: `KeychainError`.
    func authorization(
        for connection: String,
        serverURL: String,
        rejected: String
    ) async throws(KeychainError) -> String? {
        try await renew(connection, serverURL: serverURL, rejected: rejected)
    }

    /// Renews the tokens under the lock, unless another holder renewed them since; a server that will not take the
    /// sign-in any more leaves it expired.
    private func renew(_ connection: String, serverURL: String, rejected: String?) async throws(KeychainError)
        -> String?
    {
        guard let held = await lock.take([connection]) else { return nil }
        defer { held.release() }
        guard let read = try await secrets.signIn(of: connection), case .signedIn = read.status(serverURL: serverURL)
        else { return nil }
        let isDue = rejected.map { read.authorization == $0 } ?? read.needsRefresh(at: now())
        guard isDue else { return read.authorization }
        // Without a refresh token only a new sign-in helps, once the server refuses the access token.
        let keeping = rejected == nil ? read.authorization : nil
        guard let request = try? read.refreshRequest() else {
            guard rejected != nil else { return keeping }
            return try await write(read.expiring(), over: read, of: connection, serverURL: serverURL)
        }
        let renewed: MCPSignIn
        do throws(MCPSignInError) {
            let reply = try await http.send(request)
            do throws(MCPOAuthError) {
                renewed = read.refreshed(
                    with: try MCPOAuthTokenAnswer.parse(status: reply.status, body: reply.body),
                    at: now()
                )
            } catch {
                guard let after = read.afterFailedRefresh(error) else {
                    Self.log.error("A sign-in could not be renewed", error: error, context: connection)
                    return keeping
                }
                Self.log.info("A sign-in expired", detail: connection)
                renewed = after
            }
        } catch {
            Self.log.error("A sign-in could not be renewed", error: error, context: connection)
            return keeping
        }
        return try await write(renewed, over: read, of: connection, serverURL: serverURL)
    }

    /// Saves `record` unless the one in Keychain changed since `read`, and returns the `Authorization` that holds now.
    private func write(
        _ record: MCPSignIn,
        over read: MCPSignIn,
        of connection: String,
        serverURL: String
    ) async throws(KeychainError) -> String? {
        let current = try await secrets.signIn(of: connection)
        guard MCPSignIn.mayReplace(current, readAs: read) else {
            guard let current, case .signedIn = current.status(serverURL: serverURL) else { return nil }
            return current.authorization
        }
        try await secrets.setSignIn(record, of: connection)
        return record.authorization
    }

    // MARK: - Sign out

    /// Signs this Mac out of the connection's server: the tokens go, the client stays for the next sign-in, and the
    /// server is asked to revoke the grant; a revocation that fails does not keep the user signed in.
    ///
    /// - Parameter connection: The connection's full name.
    /// - Throws: `KeychainError`, when the tokens could not go.
    package func signOut(_ connection: String) async throws(KeychainError) {
        guard let held = await lock.take([connection]) else { throw .noAnswer }
        let read: MCPSignIn
        do throws(KeychainError) {
            guard let record = try await secrets.signIn(of: connection), record.session != nil || record.expired else {
                held.release()
                return
            }
            read = record
            try await secrets.setSignIn(record.signedOut(), of: connection)
        } catch {
            held.release()
            throw error
        }
        held.release()
        guard let revocation = try? read.revocationRequest() else { return }
        let http = http
        let revoked = await TimeLimit.run(within: Self.revocationLimit) { () async -> Bool in
            guard let reply = try? await http.send(revocation) else { return false }
            return (200...299).contains(reply.status)
        }
        if revoked != true { Self.log.info("A server did not revoke a sign-in", detail: connection) }
    }

    // MARK: - Sign in

    /// Signs in to an MCP server in the browser, as MCP's authorization asks: the server's metadata, its
    /// authorization server's, a client registered for the place (or the one it had), the browser's page, the tokens.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - server: Its server, values in: the headers of its config go with the first request.
    ///   - place: Which machine it is for. This Mac's record is saved in Keychain; a server's is only returned.
    ///   - open: Opens the address in the browser, `false` when it could not.
    ///   - progress: Told of each step.
    /// - Returns: The record, signed in.
    /// - Throws: `MCPSignInError`; `.cancelled` when the task was.
    package func signIn(
        _ connection: String,
        server: MCPHTTPServer,
        for place: MCPSignInPlace,
        open: @escaping @Sendable (URL) async -> Bool,
        progress: @escaping @Sendable (MCPSignInStep) -> Void = { _ in }
    ) async throws(MCPSignInError) -> MCPSignIn {
        let renamesBefore = renames.count(of: connection)
        progress(.discovering)
        let challenge = await http.challenge(of: server)
        let resource = try await resourceMetadata(of: server.url, challenge: challenge)
        let issuer = resource.authorizationServer
        let metadata = try await serverMetadata(of: issuer)
        let scope = resource.scope(challenge: challenge)
        let (client, listener) = try await client(
            for: place,
            of: connection,
            at: metadata,
            scope: scope,
            progress: progress
        )
        defer { listener.close() }
        let host = MCPSignInError.host(of: issuer)
        let pkce = MCPOAuthPKCE.make()
        let page: URL
        do throws(MCPOAuthError) {
            page = try client.authorizationURL(
                endpoint: metadata.authorizationEndpoint,
                pkce: pkce,
                state: listener.state,
                resource: resource.resource,
                scope: scope
            )
        } catch {
            throw .unusable(host: host, error)
        }
        let code = try await browse(page, of: host, listener: listener, open: open, progress: progress)
        progress(.finishing)
        let record = MCPSignIn(client: client, resource: resource.resource, scope: scope, server: metadata)
        let exchange: MCPOAuthRequest
        do throws(MCPOAuthError) {
            exchange = try client.codeExchange(
                code: code,
                pkce: pkce,
                tokenEndpoint: metadata.tokenEndpoint,
                resource: resource.resource
            )
        } catch {
            throw .unusable(host: host, error)
        }
        let reply = try await http.send(exchange)
        let signedIn: MCPSignIn
        do throws(MCPOAuthError) {
            signedIn = record.signedIn(
                with: try MCPOAuthTokenAnswer.parse(status: reply.status, body: reply.body),
                at: now()
            )
        } catch {
            if case .refused(let refusal) = error, refusal.meansClientUnknown, place == .thisMac {
                await forgetClient(of: connection)
            }
            throw Self.failure(error, host: host)
        }
        guard place == .thisMac else { return signedIn }
        guard let held = await lock.take([connection]) else {
            throw Task.isCancelled ? .cancelled : .keychain(.noAnswer)
        }
        defer { held.release() }
        guard renames.count(of: connection) == renamesBefore else { throw .cancelled }
        do throws(KeychainError) {
            try await secrets.setSignIn(signedIn, of: connection)
        } catch {
            throw .keychain(error)
        }
        return signedIn
    }

    /// Returns the client to sign in with, and the listener on its port: the one the place had, while its port is free,
    /// else a new one.
    private func client(
        for place: MCPSignInPlace,
        of connection: String,
        at metadata: MCPOAuthServerMetadata,
        scope: String?,
        progress: @Sendable (MCPSignInStep) -> Void
    ) async throws(MCPSignInError) -> (MCPOAuthClient, MCPOAuthCallbackListener) {
        let state = MCPOAuthRandom.token()
        let previous: MCPOAuthClient?
        let machine: String
        switch place {
        case .thisMac:
            machine = Self.thisMacName
            do throws(KeychainError) {
                previous = try await secrets.signIn(of: connection)?.reusableClient(issuer: metadata.issuer)
            } catch {
                throw .keychain(error)
            }
        case .server(let name, let client):
            machine = name
            previous = client.flatMap { $0.issuer == metadata.issuer ? $0 : nil }
        }
        if let previous,
            let listener = try? await MCPOAuthCallbackListener.start(port: previous.redirect.port, state: state)
        {
            return (previous, listener)
        }
        progress(.registering)
        let listener = try await MCPOAuthCallbackListener.start(port: nil, state: state)
        do throws(MCPSignInError) {
            return (try await register(at: metadata, machine: machine, port: listener.port, scope: scope), listener)
        } catch {
            listener.close()
            throw error
        }
    }

    /// Opens the authorization page and waits for the browser to bring the code back.
    private func browse(
        _ page: URL,
        of host: String,
        listener: MCPOAuthCallbackListener,
        open: @Sendable (URL) async -> Bool,
        progress: @Sendable (MCPSignInStep) -> Void
    ) async throws(MCPSignInError) -> String {
        guard !Task.isCancelled else { throw .cancelled }
        progress(.waitingForBrowser(page))
        guard await open(page) else { throw .browserDidNotOpen }
        let callback = await listener.callback(within: browserLimit)
        guard !Task.isCancelled else { throw .cancelled }
        switch callback {
        case nil: throw .timedOut
        case .refused(let refusal) where refusal.code == "access_denied": throw .cancelledInBrowser
        case .refused(let refusal): throw .refused(host: host, refusal)
        case .code(let code): return code
        }
    }

    /// Registers a client for the listener's port; a server that refuses the loopback address gets `localhost`.
    private func register(
        at metadata: MCPOAuthServerMetadata,
        machine: String,
        port: Int,
        scope: String?
    ) async throws(MCPSignInError) -> MCPOAuthClient {
        let host = MCPSignInError.host(of: metadata.issuer)
        var redirect = MCPOAuthRedirect(port: port)
        while true {
            let request: MCPOAuthRequest
            do throws(MCPOAuthError) {
                request = try MCPOAuthClient.registration(
                    at: metadata,
                    clientName: MCPOAuthClient.name(machine: machine),
                    redirect: redirect,
                    scope: scope
                )
            } catch {
                throw Self.registrationFailure(error, host: host)
            }
            let reply = try await http.send(request)
            do throws(MCPOAuthError) {
                return try MCPOAuthClient.registered(
                    status: reply.status,
                    body: reply.body,
                    issuer: metadata.issuer,
                    redirect: redirect
                )
            } catch {
                if case .refused(let refusal) = error, refusal.meansRedirectRefused, let fallback = redirect.fallback {
                    redirect = fallback
                    continue
                }
                throw Self.registrationFailure(error, host: host)
            }
        }
    }

    /// Marks this Mac's client as unknown to its server, so the next sign-in registers anew.
    private func forgetClient(of connection: String) async {
        guard let held = await lock.take([connection]) else { return }
        defer { held.release() }
        guard var record = try? await secrets.signIn(of: connection) else { return }
        record.clientRejected = true
        try? await secrets.setSignIn(record, of: connection)
    }

    // MARK: - Metadata

    private func resourceMetadata(
        of serverURL: String,
        challenge: MCPOAuthChallenge?
    ) async throws(MCPSignInError) -> MCPOAuthResourceMetadata {
        let host = MCPSignInError.host(of: serverURL)
        let addresses: [URL]
        do throws(MCPOAuthError) {
            addresses = try MCPOAuthAddress.resourceMetadata(serverURL: serverURL, challenge: challenge)
        } catch {
            throw .unusable(host: host, error)
        }
        for address in addresses {
            let reply = try await http.get(address)
            guard (200...299).contains(reply.status) else { continue }
            do throws(MCPOAuthError) {
                return try MCPOAuthResourceMetadata.parse(status: reply.status, body: reply.body, serverURL: serverURL)
            } catch {
                throw .unusable(host: host, error)
            }
        }
        throw .noSignIn(host: host)
    }

    private func serverMetadata(of issuer: String) async throws(MCPSignInError) -> MCPOAuthServerMetadata {
        let host = MCPSignInError.host(of: issuer)
        let addresses: [URL]
        do throws(MCPOAuthError) {
            addresses = try MCPOAuthAddress.authorizationServerMetadata(issuer: issuer)
        } catch {
            throw .unusable(host: host, error)
        }
        for address in addresses {
            let reply = try await http.get(address)
            guard (200...299).contains(reply.status) else { continue }
            do throws(MCPOAuthError) {
                return try MCPOAuthServerMetadata.parse(status: reply.status, body: reply.body, issuer: issuer)
            } catch {
                throw .unusable(host: host, error)
            }
        }
        throw .noSignIn(host: host)
    }

    // MARK: - Errors

    private static func failure(_ error: MCPOAuthError, host: String) -> MCPSignInError {
        switch error {
        case .refused(let refusal): .refused(host: host, refusal)
        default: .unusable(host: host, error)
        }
    }

    /// A registration the server would not take says so; one it cannot is unusable.
    private static func registrationFailure(_ error: MCPOAuthError, host: String) -> MCPSignInError {
        switch error {
        case .registrationNotOffered: .registrationRefused(host: host, nil)
        case .refused(let refusal): .registrationRefused(host: host, refusal)
        case .unreadable(let status) where (400...499).contains(status): .registrationRefused(host: host, nil)
        default: .unusable(host: host, error)
        }
    }
}

extension ConnectionSignIns: MCPSignInService {}

/// How many times each connection lost its name in this process, by the name it lost.
private final class RenameCounts: Sendable {
    private let counts = Mutex<[String: Int]>([:])

    func count(of connection: String) -> Int {
        counts.withLock { $0[connection, default: 0] }
    }

    func note(_ connections: [String]) {
        counts.withLock { counts in
            for connection in connections { counts[connection, default: 0] += 1 }
        }
    }
}
