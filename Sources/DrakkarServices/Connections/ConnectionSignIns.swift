import DrakkarCore
import DrakkarLocalFiles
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

    func wasForgotten(_ client: MCPOAuthClient) -> Bool

    /// Signs this Mac out of the connection's server.
    ///
    /// - Throws: `KeychainError`, when the tokens could not go.
    func signOut(_ connection: String) async throws(KeychainError)
}

/// Signing in to MCP HTTP servers in this Mac's browser (OAuth 2.1, as MCP's authorization asks), over the records
/// every machine keeps by the same rules (``MachineSignIns``): this Mac's are in Keychain beside the connection's
/// secrets (``ConnectionSecrets/signIn(of:)``).
package struct ConnectionSignIns: Sendable {
    /// How long the browser has to come back.
    package static let browserLimit = Duration.seconds(300)
    static let locksFolderName = "connection-sign-ins"

    private static let log = DrakkarLog(.automations)

    package let records: MachineSignIns<ConnectionSecrets>
    private let clientsServersForgot = ForgottenClients()
    private let http: MCPOAuthHTTP
    private let browserLimit: Duration
    private let now: @Sendable () -> Date

    /// Makes the sign-ins of the connections whose values `secrets` keeps.
    ///
    /// - Parameters:
    ///   - secrets: The values in Keychain.
    ///   - folder: Drakkar's Application Support folder, where the locks are.
    ///   - proxy: The proxy of This Mac's agents.
    ///   - browserLimit: How long the browser has to come back.
    ///   - lockWaitLimit: How long a record's lock is waited for.
    ///   - now: The time.
    package init(
        secrets: ConnectionSecrets,
        folder: AppSupportFolder,
        proxy: @escaping ConnectionProxySource = { nil },
        browserLimit: Duration = Self.browserLimit,
        lockWaitLimit: Duration = SignInLocks.waitLimit,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let http = MCPOAuthHTTP(proxy: proxy)
        records = MachineSignIns(
            store: secrets,
            locks: SignInLocks(
                folder: folder.url.appending(path: Self.locksFolderName, directoryHint: .isDirectory),
                makeFolder: { try? FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) },
                waitLimit: lockWaitLimit
            ),
            poster: http,
            log: Self.log,
            now: now
        )
        self.http = http
        self.browserLimit = browserLimit
        self.now = now
    }

    /// The name this Mac registers under, which the user sees among their apps at the server.
    package static var thisMacName: String {
        Host.current().localizedName ?? "Mac"
    }

    package func record(of connection: String) async throws(KeychainError) -> MCPSignIn? {
        try await records.record(of: connection)
    }

    package func wasForgotten(_ client: MCPOAuthClient) -> Bool {
        clientsServersForgot.holds(client)
    }

    package func signOut(_ connection: String) async throws(KeychainError) {
        try await records.signOut(connection)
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
        let renamesBefore = records.renames(of: connection)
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
            if case .refused(let refusal) = error, refusal.meansClientUnknown {
                if place == .thisMac {
                    await noteClientUnknown(client, of: connection)
                } else {
                    clientsServersForgot.note(client)
                }
            }
            throw Self.failure(error, host: host)
        }
        guard place == .thisMac else { return signedIn }
        let isKept: Bool
        do throws(KeychainError) {
            isKept = try await records.keep(signedIn, of: connection, unlessRenamedSince: renamesBefore)
        } catch {
            throw Task.isCancelled ? .cancelled : .keychain(error)
        }
        guard isKept else { throw .cancelled }
        return signedIn
    }

    private func noteClientUnknown(_ client: MCPOAuthClient, of connection: String) async {
        do throws(KeychainError) {
            try await records.noteClientUnknown(client.clientId, of: connection)
        } catch {
            Self.log.error("A sign-in's client was not marked as unknown", error: error, context: connection)
        }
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
                previous = try await records.record(of: connection)?.reusableClient(issuer: metadata.issuer)
            } catch {
                throw .keychain(error)
            }
        case .server(let name, let client):
            machine = name
            previous = client.flatMap {
                $0.issuer == metadata.issuer && !clientsServersForgot.holds($0) ? $0 : nil
            }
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

/// The clients of servers' sign-ins their authorization servers no longer know, remembered here too for a host too old
/// to mark its record.
private final class ForgottenClients: Sendable {
    private let clients = Mutex<Set<MCPOAuthClient>>([])

    func note(_ client: MCPOAuthClient) {
        clients.withLock { _ = $0.insert(client) }
    }

    func holds(_ client: MCPOAuthClient) -> Bool {
        clients.withLock { $0.contains(client) }
    }
}

extension ConnectionSecrets: SignInStore {
    package static var lockNotHad: KeychainError { .noAnswer }
}

extension MCPOAuthHTTP: SignInPoster {
    func post(_ request: MCPOAuthRequest) async -> (status: Int, body: Data)? {
        do throws(MCPSignInError) {
            let reply = try await send(request)
            return (reply.status, reply.body)
        } catch {
            DrakkarLog(.automations).notice("A sign-in's request did not reach its server", error: error)
            return nil
        }
    }
}
