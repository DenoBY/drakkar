#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an MCP server says of itself as a protected resource (RFC 9728): who signs in to it and for what.
package struct MCPOAuthResourceMetadata: Sendable, Hashable {
    /// The resource identifier, sent as `resource` when asking for tokens (RFC 8707).
    package var resource: String
    /// The authorization servers, by issuer; never empty.
    package var authorizationServers: [String]
    /// The scopes the resource takes.
    package var scopesSupported: [String]

    package init(resource: String, authorizationServers: [String], scopesSupported: [String] = []) {
        self.resource = resource
        self.authorizationServers = authorizationServers
        self.scopesSupported = scopesSupported
    }

    /// Reads the metadata and checks it is about the server at `serverURL`.
    ///
    /// - Parameters:
    ///   - status: The HTTP status it came with.
    ///   - body: The body.
    ///   - serverURL: The connection's address.
    /// - Returns: The metadata.
    /// - Throws: `MCPOAuthError`: `unreadable`, `otherResource` or `noAuthorizationServer`.
    package static func parse(status: Int, body: Data, serverURL: String) throws(MCPOAuthError) -> Self {
        guard (200...299).contains(status), let json = try? JSONDecoder().decode(JSONValue.self, from: body),
            let resource = json["resource"]?.stringValue
        else { throw .unreadable(status: status) }
        guard MCPOAuthAddress.isResource(resource, of: serverURL) else { throw .otherResource(resource) }
        let servers = strings(json["authorization_servers"])
        guard !servers.isEmpty else { throw .noAuthorizationServer }
        return MCPOAuthResourceMetadata(
            resource: resource,
            authorizationServers: servers,
            scopesSupported: strings(json["scopes_supported"])
        )
    }

    /// The authorization server to sign in with: the first one listed.
    package var authorizationServer: String { authorizationServers[0] }

    /// Returns the scopes to ask for: the challenge's, else all the resource takes; `nil` to leave them to the server.
    package func scope(challenge: MCPOAuthChallenge?) -> String? {
        if let scope = challenge?.scope { return scope }
        return scopesSupported.isEmpty ? nil : scopesSupported.joined(separator: " ")
    }

    fileprivate static func strings(_ value: JSONValue?) -> [String] {
        (value?.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
    }
}

/// What an authorization server says of itself (RFC 8414): its endpoints and what they take.
package struct MCPOAuthServerMetadata: Sendable, Hashable {
    /// The issuer it was asked as, which a registered client belongs to.
    package var issuer: String
    package var authorizationEndpoint: String
    package var tokenEndpoint: String
    /// Where a client registers itself (RFC 7591); `nil` when the server lets none.
    package var registrationEndpoint: String?
    /// Where a token is revoked (RFC 7009).
    package var revocationEndpoint: String?
    /// The ways a client may prove itself at the token endpoint; empty when the server does not say.
    package var tokenEndpointAuthMethods: [String]

    package init(
        issuer: String,
        authorizationEndpoint: String,
        tokenEndpoint: String,
        registrationEndpoint: String? = nil,
        revocationEndpoint: String? = nil,
        tokenEndpointAuthMethods: [String] = []
    ) {
        self.issuer = issuer
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.registrationEndpoint = registrationEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.tokenEndpointAuthMethods = tokenEndpointAuthMethods
    }

    /// Reads the metadata of the authorization server `issuer` and checks every endpoint is secure.
    ///
    /// The issuer it names must be on the origin it was asked of; a server that lists PKCE methods must list S256.
    ///
    /// - Parameters:
    ///   - status: The HTTP status it came with.
    ///   - body: The body.
    ///   - issuer: The authorization server, as the resource's metadata names it.
    /// - Returns: The metadata.
    /// - Throws: `MCPOAuthError`: `unreadable`, `otherIssuer`, `insecureAddress` or `noS256`.
    package static func parse(status: Int, body: Data, issuer: String) throws(MCPOAuthError) -> Self {
        guard (200...299).contains(status), let json = try? JSONDecoder().decode(JSONValue.self, from: body),
            let authorization = json["authorization_endpoint"]?.stringValue,
            let token = json["token_endpoint"]?.stringValue
        else { throw .unreadable(status: status) }
        if let named = json["issuer"]?.stringValue, !MCPOAuthAddress.isSameOrigin(named, as: issuer) {
            throw .otherIssuer(named)
        }
        let registration = json["registration_endpoint"]?.stringValue
        let revocation = json["revocation_endpoint"]?.stringValue
        for endpoint in [authorization, token] + [registration, revocation].compactMap(\.self) {
            _ = try MCPOAuthAddress.secure(endpoint)
        }
        let methods = MCPOAuthResourceMetadata.strings(json["code_challenge_methods_supported"])
        guard methods.isEmpty || methods.contains("S256") else { throw .noS256 }
        return MCPOAuthServerMetadata(
            issuer: issuer,
            authorizationEndpoint: authorization,
            tokenEndpoint: token,
            registrationEndpoint: registration,
            revocationEndpoint: revocation,
            tokenEndpointAuthMethods: MCPOAuthResourceMetadata.strings(json["token_endpoint_auth_methods_supported"])
        )
    }
}
