#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why signing in to an MCP server, or renewing its sign-in, did not go through.
///
/// It never holds a token or a code: the only words of the server it keeps are those of its error answer.
package enum MCPOAuthError: Error, Sendable, Hashable {
    /// An address of the sign-in is neither https nor on this machine.
    case insecureAddress(String)
    /// The server's metadata is about another resource than the connection's address.
    case otherResource(String)
    /// The authorization server's metadata names an issuer elsewhere than the server it came from.
    case otherIssuer(String)
    /// The resource's metadata names no authorization server.
    case noAuthorizationServer
    /// The authorization server does not let a client register itself.
    case registrationNotOffered
    /// The authorization server does not take PKCE with S256.
    case noS256
    /// An answer is not what its endpoint gives, with the HTTP status it came with.
    case unreadable(status: Int)
    /// The server refused, in OAuth's words.
    case refused(MCPOAuthRefusal)

    /// Returns the error an answer other than success brings: the server's refusal, or an unreadable answer.
    ///
    /// - Parameters:
    ///   - status: The HTTP status.
    ///   - body: The body.
    /// - Returns: The error.
    package static func answer(status: Int, body: Data) -> MCPOAuthError {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: body),
            let code = json["error"]?.stringValue, !code.isEmpty
        else { return .unreadable(status: status) }
        return .refused(MCPOAuthRefusal(code: code, detail: json["error_description"]?.stringValue))
    }
}

/// An OAuth error answer: its code, such as `invalid_grant`, and the server's own explanation.
package struct MCPOAuthRefusal: Sendable, Hashable {
    package var code: String
    package var detail: String?

    package init(code: String, detail: String? = nil) {
        self.code = code
        self.detail = detail
    }

    /// Whether the grant is gone for good, so only a new sign-in helps.
    package var meansExpired: Bool { code == "invalid_grant" }

    /// Whether a registration was refused for its address, so the same port under `localhost` is worth a try.
    package var meansRedirectRefused: Bool { ["invalid_redirect_uri", "invalid_client_metadata"].contains(code) }

    /// Whether the server no longer knows the client, so the next sign-in registers anew.
    package var meansClientUnknown: Bool { ["invalid_client", "unauthorized_client"].contains(code) }
}
