#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The token endpoint's answer to a code exchange or a renewal; its tokens are never printed or reflected.
package struct MCPOAuthTokenAnswer: Sendable, Hashable {
    package var accessToken: String
    /// A new refresh token, `nil` when the server keeps the one it gave before.
    package var refreshToken: String?
    /// How long the access token lasts, `nil` when the server does not say.
    package var expiresIn: Int?
    /// The scopes granted, `nil` when they are the ones asked for.
    package var scope: String?

    package init(accessToken: String, refreshToken: String? = nil, expiresIn: Int? = nil, scope: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresIn = expiresIn
        self.scope = scope
    }

    /// Reads the answer.
    ///
    /// - Parameters:
    ///   - status: The HTTP status.
    ///   - body: The body.
    /// - Returns: The tokens.
    /// - Throws: `MCPOAuthError`: `refused` (``MCPOAuthRefusal/meansExpired`` for a grant that is gone) or
    ///   `unreadable`, also for a token of a type other than Bearer.
    package static func parse(status: Int, body: Data) throws(MCPOAuthError) -> Self {
        guard (200...299).contains(status) else { throw .answer(status: status, body: body) }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: body),
            let access = json["access_token"]?.stringValue, !access.isEmpty,
            json["token_type"]?.stringValue.map({ $0.lowercased() == "bearer" }) ?? true
        else { throw .unreadable(status: status) }
        // Some servers send `expires_in` as text.
        let expiresIn = json["expires_in"]?.intValue ?? json["expires_in"]?.stringValue.flatMap { Int($0) }
        return MCPOAuthTokenAnswer(
            accessToken: access,
            refreshToken: json["refresh_token"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            expiresIn: expiresIn.flatMap { $0 > 0 ? $0 : nil },
            scope: json["scope"]?.stringValue
        )
    }
}

extension MCPOAuthTokenAnswer: CustomStringConvertible, CustomReflectable {
    package var description: String { "OAuth tokens" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the browser brings back to the loopback listener.
package enum MCPOAuthCallback: Sendable, Hashable {
    /// The code to exchange for tokens.
    case code(String)
    /// The user or the server said no, such as `access_denied`.
    case refused(MCPOAuthRefusal)

    /// Reads a request the listener got.
    ///
    /// Only a request to ``MCPOAuthRedirect/path`` that brings back the sign-in's `state` is its answer: anything
    /// else on the port is ignored, so a stray or forged request neither ends nor steers the sign-in.
    ///
    /// - Parameters:
    ///   - target: The request target, the path and the query: `/callback?code=…&state=…`.
    ///   - state: The sign-in's `state`.
    /// - Returns: The answer, `nil` for a request that is not it.
    package static func parse(target: String, state: String) -> MCPOAuthCallback? {
        // `+` is a space in a form's query, which `URLComponents` does not know.
        guard target.hasPrefix("/"), let parts = URLComponents(string: target.replacing("+", with: "%20")),
            parts.percentEncodedPath == MCPOAuthRedirect.path
        else { return nil }
        var fields: [String: String] = [:]
        for item in parts.queryItems ?? [] where fields[item.name] == nil {
            fields[item.name] = item.value ?? ""
        }
        guard !state.isEmpty, fields["state"] == state else { return nil }
        if let error = fields["error"], !error.isEmpty {
            return .refused(MCPOAuthRefusal(code: error, detail: fields["error_description"]))
        }
        guard let code = fields["code"], !code.isEmpty else { return nil }
        return .code(code)
    }
}

extension MCPOAuthCallback: CustomStringConvertible, CustomReflectable {
    package var description: String {
        switch self {
        case .code: "OAuth code"
        case .refused(let refusal): "OAuth refusal \(refusal.code)"
        }
    }

    package var customMirror: Mirror { Mirror(self, children: []) }
}
