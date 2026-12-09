#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The addresses of a sign-in: which ones it may send to, where metadata is looked for, and whose resource is whose.
package enum MCPOAuthAddress {
    /// Returns `text` as an address a sign-in may send to: https, or http only to this machine.
    ///
    /// Tokens and codes go to these addresses, so one that a network in between could read or change is refused.
    ///
    /// - Parameter text: The address.
    /// - Returns: The address.
    /// - Throws: `MCPOAuthError.insecureAddress`.
    package static func secure(_ text: String) throws(MCPOAuthError) -> URL {
        guard let parts = URLComponents(string: text), let host = parts.host, !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.fragment == nil,
            let url = parts.url
        else { throw .insecureAddress(text) }
        switch parts.scheme?.lowercased() {
        case "https": return url
        case "http" where AgentProxyAddress.isLoopback(host: host): return url
        default: throw .insecureAddress(text)
        }
    }

    /// Whether a token may go to `text`: https, or http only to this machine.
    package static func isSecure(_ text: String) -> Bool {
        (try? secure(text)) != nil
    }

    /// Returns where to look for the metadata of the resource at `serverURL`, in order (RFC 9728).
    ///
    /// The challenge's address alone when it names one; otherwise the well-known address with the server's path, then
    /// without it. A server that is not secure itself has none: its token would travel in the clear.
    ///
    /// - Parameters:
    ///   - serverURL: The MCP server's address.
    ///   - challenge: The challenge of its 401, if it had one.
    /// - Returns: The addresses.
    /// - Throws: `MCPOAuthError.insecureAddress`.
    package static func resourceMetadata(
        serverURL: String,
        challenge: MCPOAuthChallenge?
    ) throws(MCPOAuthError) -> [URL] {
        _ = try secure(serverURL)
        if let named = challenge?.resourceMetadata { return [try secure(named)] }
        let (origin, path) = try split(serverURL)
        let name = "/.well-known/oauth-protected-resource"
        return try unique(path.isEmpty ? [origin + name] : [origin + name + path, origin + name])
    }

    /// Returns where to look for an authorization server's metadata, in order (RFC 8414, then OpenID Connect).
    ///
    /// An issuer with a path is looked for with the path after the well-known name, then after the path.
    ///
    /// - Parameter issuer: The authorization server, as the resource's metadata names it.
    /// - Returns: The addresses.
    /// - Throws: `MCPOAuthError.insecureAddress`.
    package static func authorizationServerMetadata(issuer: String) throws(MCPOAuthError) -> [URL] {
        let (origin, path) = try split(issuer)
        let names = ["/.well-known/oauth-authorization-server", "/.well-known/openid-configuration"]
        guard !path.isEmpty else { return try unique(names.map { origin + $0 }) }
        return try unique(names.flatMap { [origin + $0 + path, origin + path + $0] })
    }

    /// Whether `resource`, as a resource's metadata names it, is the MCP server at `serverURL`.
    ///
    /// The same origin, and a path that is the server's or one of its parents, whole segments; the query is not
    /// compared, as a key in it is no part of what the resource is.
    ///
    /// - Parameters:
    ///   - resource: The resource identifier.
    ///   - serverURL: The connection's address.
    /// - Returns: Whether they are the same resource.
    package static func isResource(_ resource: String, of serverURL: String) -> Bool {
        guard let resource = canonical(resource), let server = canonical(serverURL) else { return false }
        return resource.origin == server.origin && server.segments.starts(with: resource.segments)
    }

    /// Whether `issuer`, as a server's metadata names itself, is on the same origin as the one it was asked of.
    package static func isSameOrigin(_ issuer: String, as server: String) -> Bool {
        guard let issuer = canonical(issuer), let server = canonical(server) else { return false }
        return issuer.origin == server.origin
    }

    /// Returns the origin of a secure address, `https://host[:port]`, and its path without a trailing slash.
    private static func split(_ text: String) throws(MCPOAuthError) -> (origin: String, path: String) {
        _ = try secure(text)
        guard var parts = URLComponents(string: text) else { throw .insecureAddress(text) }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        parts.percentEncodedPath = ""
        parts.percentEncodedQuery = nil
        guard let origin = parts.string else { throw .insecureAddress(text) }
        return (origin, path)
    }

    private static func unique(_ texts: [String]) throws(MCPOAuthError) -> [URL] {
        var seen = Set<String>()
        var urls: [URL] = []
        for text in texts where seen.insert(text).inserted {
            urls.append(try secure(text))
        }
        return urls
    }

    private static func canonical(_ text: String) -> (origin: String, segments: [Substring])? {
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
            let host = parts.host?.lowercased(), !host.isEmpty
        else { return nil }
        let defaultPort = ["https": 443, "http": 80][scheme]
        let port = parts.port.flatMap { $0 == defaultPort ? nil : $0 }
        let origin = "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
        return (origin, parts.percentEncodedPath.split(separator: "/"))
    }
}
