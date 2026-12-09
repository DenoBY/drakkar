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

    /// True for a `NO_PROXY` entry that names only this machine: a loopback host, or a range inside 127.0.0.0/8.
    private static func isLoopback(entry: String) -> Bool {
        let parts = entry.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return AgentProxyAddress.isLoopback(host: entry) }
        guard let bits = Int(parts[1]), (8...32).contains(bits) else { return false }
        return AgentProxyAddress.isLoopback(host: String(parts[0]))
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
        let typed = parts.userInfo.map(AgentProxyAddress.credentials(of:))
        let noProxy = environment["NO_PROXY"] ?? environment["no_proxy"] ?? ""
        let bypass = noProxy.split(separator: ",")
            .map { $0.trimming(.whitespaces) }
            .filter { !$0.isEmpty && !isLoopback(entry: $0) }
        return AgentProxy(
            address: "\(parts.scheme)://\(parts.endpoint)",
            user: typed?.user ?? "",
            password: typed?.password ?? "",
            bypass: bypass.joined(separator: ", ")
        )
    }
}
