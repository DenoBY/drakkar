#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension AgentProxy {
    package static let variableNames: Set<String> = {
        let upper = ["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY"]
        return Set(upper + upper.map { $0.lowercased() })
    }()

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
    package static func inEnvironment(_ environment: [String: String]) -> AgentProxy? {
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
