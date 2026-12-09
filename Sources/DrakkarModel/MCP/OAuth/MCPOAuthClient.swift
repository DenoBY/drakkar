#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where the browser brings the sign-in back: a port on this machine's loopback.
package struct MCPOAuthRedirect: Sendable, Hashable, Codable {
    /// How the address names this machine.
    package enum Host: String, Sendable, Hashable, Codable {
        case loopbackIP = "127.0.0.1"
        case localhost
    }

    /// The only path the listener answers.
    package static let path = "/callback"

    package var host: Host
    package var port: Int

    package init(host: Host = .loopbackIP, port: Int) {
        self.host = host
        self.port = port
    }

    /// The `redirect_uri`.
    package var uri: String { "http://\(host.rawValue):\(port)\(Self.path)" }

    /// The same port under the other name, for a server that refused this one; `nil` after `localhost`.
    package var fallback: MCPOAuthRedirect? {
        host == .loopbackIP ? MCPOAuthRedirect(host: .localhost, port: port) : nil
    }
}

/// A client Drakkar registered with an authorization server (RFC 7591): one per connection and machine.
///
/// It stays after signing out or expiring, so the next sign-in reuses it and its port. The secret, when the server
/// gave one, is never printed or reflected.
package struct MCPOAuthClient: Sendable, Hashable, Codable {
    /// How the client proves itself at the token endpoint.
    package enum AuthMethod: String, Sendable, Hashable, Codable {
        case none
        case clientSecretPost = "client_secret_post"
        case clientSecretBasic = "client_secret_basic"
    }

    /// The authorization server it is registered with.
    package var issuer: String
    package var clientId: String
    package var clientSecret: String?
    package var authMethod: AuthMethod
    package var redirect: MCPOAuthRedirect

    package init(
        issuer: String,
        clientId: String,
        clientSecret: String? = nil,
        authMethod: AuthMethod = .none,
        redirect: MCPOAuthRedirect
    ) {
        self.issuer = issuer
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.authMethod = authMethod
        self.redirect = redirect
    }

    /// Returns the `client_name` it registers under, which the user sees among their apps at the server.
    package static func name(machine: String) -> String {
        "Drakkar (\(machine))"
    }

    /// Makes the registration of a public client that signs in with a code and renews with a refresh token.
    ///
    /// - Parameters:
    ///   - server: The authorization server.
    ///   - clientName: The name, ``name(machine:)``.
    ///   - redirect: Where the browser comes back; its port is the listener's.
    ///   - scope: The scopes it will ask for, if known.
    /// - Returns: The request, JSON.
    /// - Throws: `MCPOAuthError.registrationNotOffered`, `.insecureAddress`.
    package static func registration(
        at server: MCPOAuthServerMetadata,
        clientName: String,
        redirect: MCPOAuthRedirect,
        scope: String?
    ) throws(MCPOAuthError) -> MCPOAuthRequest {
        guard let endpoint = server.registrationEndpoint else { throw .registrationNotOffered }
        var fields: [String: JSONValue] = [
            "client_name": .string(clientName),
            "redirect_uris": [.string(redirect.uri)],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
        ]
        if let scope { fields["scope"] = .string(scope) }
        let body = (try? JSONEncoder().encode(JSONValue.object(fields))) ?? Data()
        return MCPOAuthRequest(
            url: try MCPOAuthAddress.secure(endpoint),
            headers: ["Content-Type": "application/json", "Accept": "application/json"],
            body: body
        )
    }

    /// Reads the answer to ``registration(at:clientName:redirect:scope:)``.
    ///
    /// - Parameters:
    ///   - status: The HTTP status.
    ///   - body: The body.
    ///   - issuer: The authorization server it was sent to.
    ///   - redirect: The redirect it registered.
    /// - Returns: The client.
    /// - Throws: `MCPOAuthError`: `refused` (``MCPOAuthRefusal/meansRedirectRefused`` for the address) or
    ///   `unreadable`.
    package static func registered(
        status: Int,
        body: Data,
        issuer: String,
        redirect: MCPOAuthRedirect
    ) throws(MCPOAuthError) -> MCPOAuthClient {
        guard (200...299).contains(status) else { throw .answer(status: status, body: body) }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: body),
            let clientId = json["client_id"]?.stringValue, !clientId.isEmpty
        else { throw .unreadable(status: status) }
        let secret = json["client_secret"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        // Without a method named, RFC 7591 means basic for a client with a secret.
        let method = json["token_endpoint_auth_method"]?.stringValue ?? (secret == nil ? "none" : "client_secret_basic")
        guard let authMethod = AuthMethod(rawValue: method), authMethod == .none || secret != nil else {
            throw .unreadable(status: status)
        }
        return MCPOAuthClient(
            issuer: issuer,
            clientId: clientId,
            clientSecret: secret,
            authMethod: authMethod,
            redirect: redirect
        )
    }

    /// Returns the address the browser opens to sign in.
    ///
    /// - Parameters:
    ///   - endpoint: The authorization endpoint.
    ///   - pkce: The sign-in's PKCE pair.
    ///   - state: The sign-in's `state`, which the callback must bring back.
    ///   - resource: The resource identifier.
    ///   - scope: The scopes, `nil` to leave them to the server.
    /// - Returns: The address.
    /// - Throws: `MCPOAuthError.insecureAddress`.
    package func authorizationURL(
        endpoint: String,
        pkce: MCPOAuthPKCE,
        state: String,
        resource: String,
        scope: String?
    ) throws(MCPOAuthError) -> URL {
        _ = try MCPOAuthAddress.secure(endpoint)
        let query = MCPOAuthForm.encode([
            ("response_type", "code"),
            ("client_id", clientId),
            ("redirect_uri", redirect.uri),
            ("code_challenge", pkce.challenge),
            ("code_challenge_method", "S256"),
            ("state", state),
            ("resource", resource),
            ("scope", scope),
        ])
        guard var parts = URLComponents(string: endpoint) else { throw .insecureAddress(endpoint) }
        parts.percentEncodedQuery = [parts.percentEncodedQuery, query].compactMap(\.self).joined(separator: "&")
        guard let url = parts.url else { throw .insecureAddress(endpoint) }
        return url
    }

    /// Makes the exchange of the callback's code for tokens.
    ///
    /// - Parameters:
    ///   - code: The code the callback brought.
    ///   - pkce: The sign-in's PKCE pair.
    ///   - tokenEndpoint: The token endpoint.
    ///   - resource: The resource identifier.
    /// - Returns: The request.
    /// - Throws: `MCPOAuthError.insecureAddress`.
    package func codeExchange(
        code: String,
        pkce: MCPOAuthPKCE,
        tokenEndpoint: String,
        resource: String
    ) throws(MCPOAuthError) -> MCPOAuthRequest {
        try tokenRequest(
            tokenEndpoint,
            [
                ("grant_type", "authorization_code"),
                ("code", code),
                ("redirect_uri", redirect.uri),
                ("code_verifier", pkce.verifier),
                ("resource", resource),
            ]
        )
    }

    /// Makes the renewal of the tokens with a refresh token.
    ///
    /// - Parameters:
    ///   - refreshToken: The refresh token.
    ///   - tokenEndpoint: The token endpoint.
    ///   - resource: The resource identifier.
    /// - Returns: The request.
    /// - Throws: `MCPOAuthError.insecureAddress`.
    package func refresh(
        _ refreshToken: String,
        tokenEndpoint: String,
        resource: String
    ) throws(MCPOAuthError) -> MCPOAuthRequest {
        try tokenRequest(
            tokenEndpoint,
            [("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("resource", resource)]
        )
    }

    /// Makes the revocation of a token (RFC 7009).
    ///
    /// - Parameters:
    ///   - token: The token.
    ///   - hint: `refresh_token` or `access_token`.
    ///   - endpoint: The revocation endpoint.
    /// - Returns: The request.
    /// - Throws: `MCPOAuthError.insecureAddress`.
    package func revocation(of token: String, hint: String, endpoint: String) throws(MCPOAuthError) -> MCPOAuthRequest {
        try tokenRequest(endpoint, [("token", token), ("token_type_hint", hint)])
    }

    private func tokenRequest(
        _ endpoint: String,
        _ fields: [(String, String?)]
    ) throws(MCPOAuthError) -> MCPOAuthRequest {
        let url = try MCPOAuthAddress.secure(endpoint)
        var all = fields
        var headers: [String: String] = [:]
        switch authMethod {
        case .none:
            all.append(("client_id", clientId))
        case .clientSecretPost:
            all.append(("client_id", clientId))
            all.append(("client_secret", clientSecret))
        case .clientSecretBasic:
            // RFC 6749 §2.3.1: both parts are form-encoded before they are joined.
            let pair = MCPOAuthForm.escaped(clientId) + ":" + MCPOAuthForm.escaped(clientSecret ?? "")
            headers["Authorization"] = "Basic " + Data(pair.utf8).base64EncodedString()
        }
        return .form(url, all, headers: headers)
    }
}

extension MCPOAuthClient: CustomStringConvertible, CustomReflectable {
    package var description: String { "OAuth client \(clientId) at \(issuer)" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}
