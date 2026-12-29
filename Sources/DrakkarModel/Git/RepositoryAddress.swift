#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// `github.com/owner/repo`, never what the origin signs in with: it leaves the machine.
package struct RepositoryAddress: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }

    package init?(origin: String) {
        // `ext::<command>` runs a program, and `user:token@host/path` reads as a path of the host `user`.
        guard !origin.contains("::"), let host = Self.host(of: origin), var path = Self.path(of: origin),
            !path.contains(where: { $0 == "@" || $0.isWhitespace })
        else { return nil }
        path = path.split(separator: "/").joined(separator: "/")
        if path.hasSuffix(".git") { path.removeLast(4) }
        guard !path.isEmpty else { return nil }
        let ignoresCase = Self.sshAliases.values.contains(host)
        rawValue = "\(host)/\(ignoresCase ? path.lowercased() : path)"
    }

    /// The other ssh hosts of a hosting, such as its ssh over port 443, by the hosting they reach: the same key and
    /// the same repositories, so one hosting.
    private static let sshAliases = [
        "ssh.github.com": "github.com",
        "altssh.gitlab.com": "gitlab.com",
        "ssh.bitbucket.org": "bitbucket.org",
    ]

    /// The hosting of an origin: `github.com` of `git@github.com:o/r.git`, `https://github.com/o/r` and
    /// `ssh://git@ssh.github.com:443/o/r`, `git.home.lan:2222` of `ssh://git@git.home.lan:2222/o/r`; `nil` for a path or
    /// a file URL.
    package static func host(of origin: String) -> String? {
        if let scheme = scheme(of: origin) {
            guard scheme != "file", let url = URL(string: origin), let host = url.host() else { return nil }
            if let hosting = sshAliases[host.lowercased()] { return hosting }
            let standard = ["ssh": 22, "git": 9418, "https": 443, "http": 80][url.scheme ?? ""]
            guard let port = url.port, port != standard else { return host.lowercased() }
            return "\(host.lowercased()):\(port)"
        }
        guard let colon = scpColon(in: origin) else { return nil }
        let host = (origin[..<colon].split(separator: "@").last.map(String.init) ?? "").lowercased()
        return host.isEmpty ? nil : sshAliases[host] ?? host
    }

    private static func path(of origin: String) -> String? {
        if scheme(of: origin) != nil { return URL(string: origin)?.path(percentEncoded: false) }
        guard let colon = scpColon(in: origin) else { return nil }
        let path = origin[origin.index(after: colon)...]
        let sshOverHTTPSPort = "443/"
        guard sshAliases[origin[..<colon].split(separator: "@").last?.lowercased() ?? ""] != nil,
            path.hasPrefix(sshOverHTTPSPort)
        else { return String(path) }
        return String(path.dropFirst(sshOverHTTPSPort.count))
    }

    private static func scheme(of origin: String) -> Substring? {
        origin.firstRange(of: "://").map { origin[..<$0.lowerBound] }
    }

    private static func scpColon(in origin: String) -> String.Index? {
        guard let colon = origin.firstIndex(of: ":"), !origin[..<colon].contains("/") else { return nil }
        return colon
    }
}
