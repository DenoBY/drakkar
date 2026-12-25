#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package typealias ConnectionProxySource = @Sendable () async -> AgentProxy?

extension AgentProxy {
    package var credentials: (user: String, password: String)? {
        let user = user.trimming(.whitespacesAndNewlines)
        guard user.isEmpty else { return (user, password) }
        guard let typed = parts?.userInfo.map(AgentProxyAddress.credentials) else { return nil }
        return (typed.user, typed.password ?? "")
    }

    var passwordSpellings: [String] {
        guard let password = credentials?.password, !password.isEmpty else { return [] }
        return [password, AgentProxyAddress.percentEncoded(password)]
    }

    package func takes(_ address: String) -> Bool {
        guard parts != nil, let url = URLComponents(string: address), let host = url.host, !host.isEmpty else {
            return false
        }
        guard !AgentProxyAddress.isLoopback(host: host) else { return false }
        let port = url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443)
        return !NoProxy.names(host: host, port: port, in: bypass)
    }

    package func taking(_ address: String) -> AgentProxy? {
        takes(address) ? self : nil
    }
}
