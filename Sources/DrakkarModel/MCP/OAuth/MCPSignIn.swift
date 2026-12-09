#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A machine's sign-in to an MCP HTTP connection: its registered client, and tokens while signed in.
///
/// Each machine keeps its own and renews it itself. The record outlives signing out and expiring, without tokens, so
/// the next sign-in reuses the client and its port. Neither it nor its parts print or reflect a token or a secret.
package struct MCPSignIn: Sendable, Hashable, Codable {
    /// The secret name the record is kept under beside a connection's secrets: never a name in a config.
    package static let secretName = "DRAKKAR_SIGN_IN"
    /// How long before the access token expires it is renewed.
    package static let refreshLead: TimeInterval = 60

    package var client: MCPOAuthClient
    /// The resource identifier signed in to; a connection whose address is another resource is not signed in.
    package var resource: String
    package var scope: String?
    package var tokenEndpoint: String
    package var revocationEndpoint: String?
    /// The tokens, `nil` when signed out or expired.
    package var session: MCPOAuthSession?
    /// Whether the server stopped taking the sign-in, so the user has to sign in again.
    package var expired: Bool
    /// Whether the server no longer knows the client, so the next sign-in registers anew.
    package var clientRejected: Bool

    package init(
        client: MCPOAuthClient,
        resource: String,
        scope: String?,
        tokenEndpoint: String,
        revocationEndpoint: String?,
        session: MCPOAuthSession? = nil,
        expired: Bool = false,
        clientRejected: Bool = false
    ) {
        self.client = client
        self.resource = resource
        self.scope = scope
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.session = session
        self.expired = expired
        self.clientRejected = clientRejected
    }

    /// Makes the record of a client about to sign in to `resource` at `server`, without tokens yet.
    package init(client: MCPOAuthClient, resource: String, scope: String?, server: MCPOAuthServerMetadata) {
        self.init(
            client: client,
            resource: resource,
            scope: scope,
            tokenEndpoint: server.tokenEndpoint,
            revocationEndpoint: server.revocationEndpoint
        )
    }

    private enum CodingKeys: String, CodingKey {
        case client, resource, scope, tokenEndpoint, revocationEndpoint, session, expired, clientRejected
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            client: try container.decode(MCPOAuthClient.self, forKey: .client),
            resource: try container.decode(String.self, forKey: .resource),
            scope: try container.decodeIfPresent(String.self, forKey: .scope),
            tokenEndpoint: try container.decode(String.self, forKey: .tokenEndpoint),
            revocationEndpoint: try container.decodeIfPresent(String.self, forKey: .revocationEndpoint),
            session: try container.decodeIfPresent(MCPOAuthSession.self, forKey: .session),
            expired: try container.decodeIfPresent(Bool.self, forKey: .expired) ?? false,
            clientRejected: try container.decodeIfPresent(Bool.self, forKey: .clientRejected) ?? false
        )
    }

    /// What the record says of the connection at `serverURL`: signed out for an address a token may not go to.
    package func status(serverURL: String) -> MCPSignInStatus {
        guard MCPOAuthAddress.isSecure(serverURL), MCPOAuthAddress.isResource(resource, of: serverURL) else {
            return .signedOut
        }
        if let session { return .signedIn(at: session.signedInAt) }
        return expired ? .expired : .signedOut
    }

    /// The client to sign in with at `issuer` again: this one, unless it belongs elsewhere or the server forgot it.
    package func reusableClient(issuer: String) -> MCPOAuthClient? {
        clientRejected || client.issuer != issuer ? nil : client
    }

    /// The `Authorization` value of a request to the server, `nil` without tokens.
    package var authorization: String? {
        session.map { "Bearer \($0.accessToken)" }
    }

    /// Whether the access token is due for renewal at `now`: it expires within ``refreshLead``.
    package func needsRefresh(at now: Date) -> Bool {
        guard let expiresAt = session?.expiresAt else { return false }
        return now >= expiresAt.addingTimeInterval(-Self.refreshLead)
    }

    /// Returns the record signed in with the tokens of a code exchange at `now`.
    package func signedIn(with answer: MCPOAuthTokenAnswer, at now: Date) -> MCPSignIn {
        var record = self
        record.session = MCPOAuthSession(
            accessToken: answer.accessToken,
            refreshToken: answer.refreshToken,
            expiresAt: answer.expiresIn.map { now.addingTimeInterval(TimeInterval($0)) },
            signedInAt: now
        )
        record.scope = answer.scope ?? scope
        record.expired = false
        record.clientRejected = false
        return record
    }

    /// Returns the record with the renewed tokens; the refresh token stays when the server did not rotate it.
    package func refreshed(with answer: MCPOAuthTokenAnswer, at now: Date) -> MCPSignIn {
        guard let session else { return self }
        var record = self
        record.session = MCPOAuthSession(
            accessToken: answer.accessToken,
            refreshToken: answer.refreshToken ?? session.refreshToken,
            expiresAt: answer.expiresIn.map { now.addingTimeInterval(TimeInterval($0)) },
            signedInAt: session.signedInAt
        )
        record.scope = answer.scope ?? scope
        return record
    }

    /// Returns the record after a renewal failed with `error`: expired when the server will not take the sign-in any
    /// more; `nil` when the failure may pass, and the record stays as it is.
    package func afterFailedRefresh(_ error: MCPOAuthError) -> MCPSignIn? {
        guard case .refused(let refusal) = error, refusal.meansExpired || refusal.meansClientUnknown else { return nil }
        var record = expiring()
        record.clientRejected = refusal.meansClientUnknown
        return record
    }

    /// Returns the record without tokens, marked expired.
    package func expiring() -> MCPSignIn {
        var record = self
        record.session = nil
        record.expired = true
        return record
    }

    /// Returns the record without tokens, as after Sign out; the client stays.
    package func signedOut() -> MCPSignIn {
        var record = self
        record.session = nil
        record.expired = false
        return record
    }

    /// Makes the renewal of the tokens, `nil` without a refresh token: then only a new sign-in helps.
    ///
    /// - Throws: `MCPOAuthError.insecureAddress`.
    package func refreshRequest() throws(MCPOAuthError) -> MCPOAuthRequest? {
        guard let refreshToken = session?.refreshToken else { return nil }
        return try client.refresh(refreshToken, tokenEndpoint: tokenEndpoint, resource: resource)
    }

    /// Makes the revocation of the sign-in's longest-lived token, `nil` without tokens or a revocation endpoint.
    ///
    /// - Throws: `MCPOAuthError.insecureAddress`.
    package func revocationRequest() throws(MCPOAuthError) -> MCPOAuthRequest? {
        guard let session, let revocationEndpoint else { return nil }
        if let refreshToken = session.refreshToken {
            return try client.revocation(of: refreshToken, hint: "refresh_token", endpoint: revocationEndpoint)
        }
        return try client.revocation(of: session.accessToken, hint: "access_token", endpoint: revocationEndpoint)
    }

    /// Which sign-in a record is: its client and when the user signed in, `nil` without tokens.
    package struct Revision: Sendable, Hashable {
        package var clientId: String
        package var signedInAt: Date?
    }

    /// Which sign-in the record is, for ``mayReplace(_:readAs:)``.
    package var revision: Revision {
        Revision(clientId: client.clientId, signedInAt: session?.signedInAt)
    }

    /// Whether a writer that read `read` may write over `current`, the record as it is now.
    ///
    /// A renewal takes time: a sign-in, Sign out or deletion meanwhile wins, and the renewed tokens are dropped
    /// rather than bring back what the user ended.
    ///
    /// - Parameters:
    ///   - current: The record now, `nil` when there is none.
    ///   - read: The record the writer read before it began.
    /// - Returns: Whether it may write.
    package static func mayReplace(_ current: MCPSignIn?, readAs read: MCPSignIn) -> Bool {
        current?.revision == read.revision
    }
}

extension MCPSignIn: CustomStringConvertible, CustomReflectable {
    package var description: String {
        "MCP sign-in (\(session != nil ? "signed in" : expired ? "expired" : "signed out"))"
    }

    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The tokens of a sign-in and when the user signed in.
///
/// Times are kept to the millisecond, as the record travels between machines, so a revision compares the same after
/// it is written and read back.
package struct MCPOAuthSession: Sendable, Hashable, Codable {
    package var accessToken: String
    package var refreshToken: String?
    /// When the access token expires, `nil` when the server did not say.
    package var expiresAt: Date?
    package var signedInAt: Date

    package init(accessToken: String, refreshToken: String?, expiresAt: Date?, signedInAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt.map(Self.milliseconds)
        self.signedInAt = Self.milliseconds(signedInAt)
    }

    private enum CodingKeys: String, CodingKey {
        case accessToken, refreshToken, expiresAt, signedInAt
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            accessToken: try container.decode(String.self, forKey: .accessToken),
            refreshToken: try container.decodeIfPresent(String.self, forKey: .refreshToken),
            expiresAt: try container.decodeIfPresent(Int64.self, forKey: .expiresAt).map(Self.date),
            signedInAt: Self.date(try container.decode(Int64.self, forKey: .signedInAt))
        )
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accessToken, forKey: .accessToken)
        try container.encodeIfPresent(refreshToken, forKey: .refreshToken)
        try container.encodeIfPresent(expiresAt.map(Self.count), forKey: .expiresAt)
        try container.encode(Self.count(signedInAt), forKey: .signedInAt)
    }

    private static func count(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    private static func milliseconds(_ date: Date) -> Date {
        Self.date(count(date))
    }
}

extension MCPOAuthSession: CustomStringConvertible, CustomReflectable {
    package var description: String { "OAuth session" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Where a machine stands with a connection's sign-in; what the window shows, without tokens.
package enum MCPSignInStatus: Sendable, Hashable, Codable {
    case signedIn(at: Date)
    /// The server stopped taking the sign-in.
    case expired
    case signedOut
}
