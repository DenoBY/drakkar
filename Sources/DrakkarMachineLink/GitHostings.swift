import DrakkarProtocol
import DrakkarUI
import Foundation

/// A project of this Mac and its origin, as the git hostings of a server count them.
package struct ProjectOrigin: Hashable, Sendable {
    /// Its name, as Welcome shows it.
    package var project: String
    package var origin: String

    package init(project: String, origin: String) {
        self.project = project
        self.origin = origin
    }
}

/// The git hostings a server's key goes to: the common ones and those of the projects' origins.
package enum GitHostings {
    /// The pages where a user adds an ssh key, by hosting.
    static let keysPages = [
        "github.com": "https://github.com/settings/keys",
        "gitlab.com": "https://gitlab.com/-/user_settings/ssh_keys",
        "bitbucket.org": "https://bitbucket.org/account/settings/ssh-keys/",
    ]

    /// The common hostings, then the others of `projects`' origins in their first order, each with the names of the
    /// projects there, each name once.
    package static func of(_ projects: [ProjectOrigin]) -> [GitHosting] {
        var hostings = GitAccessCall.greetingHostings.map { GitHosting(host: $0, keysPage: keysPages[$0]) }
        for project in projects {
            guard let host = host(of: project.origin) else { continue }
            if let index = hostings.firstIndex(where: { $0.host == host }) {
                if !hostings[index].projects.contains(project.project) { hostings[index].projects.append(project.project) }
            } else {
                hostings.append(GitHosting(host: host, keysPage: keysPages[host], projects: [project.project]))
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

    /// What Check access shows of the server's `git ls-remote`, or with `greeting` of a hosting's ssh greeting.
    package static func access(_ remote: GitRemoteAccess?, greeting: Bool = false) -> GitHosting.Access {
        switch remote {
        case .reachable: greeting ? .keyAccepted : .fetchAndPush
        case .denied(let message), .unreachable(let message), .failed(let message): .denied(message)
        case nil: .unchecked
        }
    }
}
