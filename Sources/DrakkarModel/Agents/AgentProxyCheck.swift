#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a check of the proxy went: a request through it to the host the agents talk to, made on the machine whose
/// agents use it.
package enum AgentProxyCheck: Codable, Hashable, Sendable {
    /// `host` answered after `milliseconds`; `throughProxy` is false when Drakkar set no proxy there.
    case reached(host: String, milliseconds: Int, throughProxy: Bool)
    /// The proxy wants a sign-in it did not get or refused: HTTP 407.
    case proxyRefusedSignIn
    /// Nothing answered at `endpoint`: the proxy's `host:port`, or the agents' host's without a proxy.
    case unreachable(endpoint: String)
    /// The agents' host answered, and refused the machine itself: its maker does not serve every country and network,
    /// and another way out, such as a proxy, may help `program`.
    case refused(maker: String, program: String, status: Int)
    /// Something else, in curl's words or the proxy's status, such as a refused TLS or a 403.
    case failed(String)

    /// Whether the agents reach their host.
    package var isReached: Bool {
        if case .reached = self { return true }
        return false
    }

    /// The checks of several agents' hosts in one: the first that did not reach its own, else all the hosts.
    package static func summary(_ checks: [AgentProxyCheck]) -> AgentProxyCheck? {
        if let failed = checks.first(where: { !$0.isReached }) { return failed }
        var hosts: [String] = []
        var slowest = 0
        var isProxied = false
        for case .reached(let host, let milliseconds, let throughProxy) in checks {
            hosts.append(host)
            slowest = max(slowest, milliseconds)
            isProxied = throughProxy
        }
        guard !hosts.isEmpty else { return nil }
        return .reached(host: hosts.joined(separator: " and "), milliseconds: slowest, throughProxy: isProxied)
    }

    /// The words of the status line, `from` naming the server the check ran on.
    ///
    /// - Parameters:
    ///   - machine: The server's name; `nil` leaves the machine unnamed.
    ///   - isServer: Whether the machine is a server rather than This Mac.
    /// - Returns: Such as `Reaches api.anthropic.com from dev-1`.
    package func words(from machine: String? = nil, isServer: Bool = false) -> String {
        let from = machine.map { " from \($0)" } ?? ""
        switch self {
        case .reached(let host, _, let throughProxy):
            return "Reaches \(host)" + (throughProxy ? "" : " directly") + from
        case .proxyRefusedSignIn: return "Proxy refused the sign-in (407)"
        case .unreachable(let endpoint): return "Can't reach \(endpoint)" + from
        case .refused(let maker, let program, let status):
            let place = machine ?? (isServer ? "this server" : "this Mac")
            return "\(maker) refuses \(place) (\(status)): \(program) may need a proxy"
        case .failed(let reason): return reason
        }
    }

    /// The muted words after the status: the time of a request that went, the hint of a 407.
    package var meta: String? {
        switch self {
        case .reached(_, let milliseconds, _): "\(milliseconds) ms"
        case .proxyRefusedSignIn: "check User and Password"
        case .unreachable, .refused, .failed: nil
        }
    }
}

/// The check of a proxy, the same on This Mac and a server.
///
/// `curl` asks the host an agent talks to, which the agent's adapter names, with only the proxy's variables, and its
/// answer is read into an ``AgentProxyCheck``.
///
/// The proxy goes in the environment, not on the command line, where any user of the machine would read its
/// password. Any HTTP answer of the host counts, but the refusal of a machine: the check is whether it is reached, not
/// whether a request is valid.
package struct AgentProxyProbe: Hashable, Sendable {
    /// The host the agents talk to, asked over HTTPS.
    package let host: String
    /// Whose host it is and the program it is for, where it answers 403 to machines it does not serve; `nil` for one
    /// whose every answer means it is reached.
    package let refusal: Refusal?
    /// Seconds curl may take to connect, and in all.
    static let connectLimit = "10"
    static let totalLimit = "20"

    package struct Refusal: Hashable, Sendable {
        package let maker: String
        package let program: String
        fileprivate static let status = 403

        package init(maker: String, program: String) {
            self.maker = maker
            self.program = program
        }
    }

    package init(host: String, refusal: Refusal? = nil) {
        self.host = host
        self.refusal = refusal
    }

    /// The arguments of `curl`.
    package var arguments: [String] {
        [
            "-sS", "-o", "/dev/null", "--connect-timeout", Self.connectLimit, "--max-time", Self.totalLimit,
            "-w", "%{http_connect} %{http_code} %{time_total}", "https://\(host)/",
        ]
    }

    /// The whole environment of `curl`, with nothing but the proxy's variables and `PATH`.
    ///
    /// - Parameters:
    ///   - proxy: The proxy checked; `nil` checks the way without one.
    ///   - path: `PATH` to find `curl` and what it loads by.
    /// - Returns: The variables.
    package static func environment(proxy: AgentProxy?, path: String) -> [String: String] {
        var variables = proxy?.variables ?? [:]
        variables["PATH"] = path
        return variables
    }

    /// What curl's run tells.
    ///
    /// - Parameters:
    ///   - status: curl's exit status; 127 when it is not installed.
    ///   - output: What `-w` printed: the CONNECT status, the HTTP status and the seconds taken.
    ///   - errorOutput: curl's message.
    ///   - proxy: The proxy checked; `nil` without one.
    /// - Returns: The result.
    package func result(status: Int32, output: String, errorOutput: String, proxy: AgentProxy?) -> AgentProxyCheck {
        let fields = output.split(separator: " ").map(String.init)
        let connect = fields.first.flatMap { Int($0) } ?? 0
        let http = fields.count > 1 ? Int(fields[1]) ?? 0 : 0
        let seconds = fields.count > 2 ? Double(fields[2]) ?? 0 : 0
        if connect == 407 || http == 407 { return .proxyRefusedSignIn }
        if status == 0, http == Refusal.status, let refusal {
            return .refused(maker: refusal.maker, program: refusal.program, status: http)
        }
        if status == 0, http > 0 {
            return .reached(host: host, milliseconds: Int((seconds * 1000).rounded()), throughProxy: proxy != nil)
        }
        let endpoint = proxy?.endpoint ?? "\(host):443"
        switch status {
        case 127: return .failed("curl is not installed")
        // Couldn't resolve the proxy or the host, couldn't connect, timed out.
        case 5, 6, 7, 28: return .unreachable(endpoint: endpoint)
        default: break
        }
        if connect > 0, connect != 200 { return .failed("The proxy answered \(connect)") }
        let words = errorOutput.split(whereSeparator: \.isNewline).last.map { $0.trimming(.whitespaces) } ?? ""
        return .failed(words.isEmpty ? "curl failed (\(status))" : words)
    }
}
