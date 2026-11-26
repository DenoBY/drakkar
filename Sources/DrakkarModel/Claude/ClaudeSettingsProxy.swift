#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The HTTP or HTTPS proxy in `env` of the user's Claude Code settings, as Drakkar's fields take it: what Settings ›
/// Proxy imports on its first start, and what a server on Same as This Mac gets while This Mac is on None.
package enum ClaudeSettingsProxy {
    /// The proxy of `env` in a settings file's `data`.
    ///
    /// - Parameter data: The settings file's bytes.
    /// - Returns: The proxy; `nil` when the file is not a settings object or its `env` has no HTTP or HTTPS proxy.
    package static func proxy(fromSettings data: Data) -> AgentProxy? {
        guard let settings = try? JSONDecoder().decode(JSONValue.self, from: data),
            let env = settings["env"]?.objectValue
        else { return nil }
        return proxy(fromEnvironment: env.compactMapValues(\.stringValue))
    }

    /// The proxy of `environment`: `HTTPS_PROXY`, else `HTTP_PROXY`, either spelling, whichever is HTTP or HTTPS.
    ///
    /// A user and password in the URL go to their fields; `NO_PROXY` without loopback, which Drakkar adds itself,
    /// is the bypass. A SOCKS proxy, as `ALL_PROXY=socks5://…` often is, is not taken.
    ///
    /// - Parameter environment: The variables.
    /// - Returns: The proxy, `nil` when there is none Drakkar can use.
    package static func proxy(fromEnvironment environment: [String: String]) -> AgentProxy? {
        let candidates = ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"].compactMap { environment[$0] }
        guard let url = candidates.first(where: { (try? AgentProxyAddress($0)) != nil }),
            let parts = try? AgentProxyAddress(url)
        else { return nil }
        var user = ""
        var password = ""
        if let info = parts.userInfo {
            if let colon = info.firstIndex(of: ":") {
                user = AgentProxyAddress.percentDecoded(String(info[..<colon]))
                password = AgentProxyAddress.percentDecoded(String(info[info.index(after: colon)...]))
            } else {
                user = AgentProxyAddress.percentDecoded(info)
            }
        }
        let noProxy = environment["NO_PROXY"] ?? environment["no_proxy"] ?? ""
        let bypass = noProxy.split(separator: ",")
            .map { $0.trimming(.whitespaces) }
            .filter { !$0.isEmpty && !AgentProxyAddress.isLoopback(host: $0) }
        return AgentProxy(
            address: "\(parts.scheme)://\(parts.endpoint)",
            user: user,
            password: password,
            bypass: bypass.joined(separator: ", ")
        )
    }
}
