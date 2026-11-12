import DrakkarProtocol
import DrakkarUI
import Foundation

/// The git hostings of the projects' origins, where a server's key goes.
package enum GitHostings {
    /// The pages where a user adds an ssh key, by hosting.
    static let keysPages = [
        "github.com": "https://github.com/settings/keys",
        "gitlab.com": "https://gitlab.com/-/user_settings/ssh_keys",
        "bitbucket.org": "https://bitbucket.org/account/settings/ssh-keys/",
    ]

    /// The hostings of `origins`, in their first order, each with how many projects it holds.
    package static func of(_ origins: [String]) -> [GitHosting] {
        var hostings: [GitHosting] = []
        for host in origins.compactMap(host(of:)) {
            if let index = hostings.firstIndex(where: { $0.host == host }) {
                hostings[index].projects += 1
            } else {
                hostings.append(GitHosting(host: host, keysPage: keysPages[host], projects: 1))
            }
        }
        return hostings
    }

    /// The hosting of an origin: `github.com` of `git@github.com:o/r.git` and `https://github.com/o/r`,
    /// `git.home.lan:2222` of `ssh://git@git.home.lan:2222/o/r`; `nil` for a path or a file URL.
    package static func host(of origin: String) -> String? {
        if let scheme = origin.firstRange(of: "://") {
            guard origin[..<scheme.lowerBound] != "file", let url = URL(string: origin), let host = url.host() else {
                return nil
            }
            let standard = ["ssh": 22, "git": 9418, "https": 443, "http": 80][url.scheme ?? ""]
            guard let port = url.port, port != standard else { return host.lowercased() }
            return "\(host.lowercased()):\(port)"
        }
        // scp-like: `[user@]host:path`, the host without a slash before the colon.
        guard let colon = origin.firstIndex(of: ":"), !origin[..<colon].contains("/") else { return nil }
        let host = origin[..<colon].split(separator: "@").last.map(String.init) ?? ""
        return host.isEmpty ? nil : host.lowercased()
    }

    /// What Check access shows of the server's `git ls-remote`.
    package static func access(_ remote: GitRemoteAccess?) -> GitHosting.Access {
        switch remote {
        case .reachable: .fetchAndPush
        case .denied(let message), .unreachable(let message), .failed(let message): .denied(message)
        case nil: .unchecked
        }
    }
}
