import DrakkarProtocol
import DrakkarState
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

/// The git hostings a server's key goes to: those of the projects' origins.
package enum GitHostings {
    /// The pages where a user adds an ssh key, by hosting.
    static let keysPages = [
        "github.com": "https://github.com/settings/keys",
        "gitlab.com": "https://gitlab.com/-/user_settings/ssh_keys",
        "bitbucket.org": "https://bitbucket.org/account/settings/ssh-keys/",
    ]

    /// The hostings of the origins of `projects`, in their first order.
    ///
    /// Each has the names of the projects there, each name once; a hosting no project is on is not one.
    package static func of(_ projects: [ProjectOrigin]) -> [GitHosting] {
        var hostings: [GitHosting] = []
        for project in projects {
            guard let host = host(of: project.origin) else { continue }
            if let index = hostings.firstIndex(where: { $0.host == host }) {
                if !hostings[index].projects.contains(project.project) {
                    hostings[index].projects.append(project.project)
                }
            } else {
                hostings.append(GitHosting(host: host, keysPage: keysPages[host], projects: [project.project]))
            }
        }
        return hostings
    }

    /// Each origin of the repositories of `projects`, with its project's name, as the hostings count them.
    ///
    /// A folder of several repositories counts once on each hosting.
    package static func origins(of projects: [ProjectOrigins]) -> [ProjectOrigin] {
        projects.flatMap { project in
            project.origins.map { ProjectOrigin(project: project.project.name, origin: $0) }
        }
    }

    /// The other ssh hosts of a hosting, such as its ssh over port 443, by the hosting they reach: the same key and
    /// the same repositories, so one hosting.
    static let sshAliases = [
        "ssh.github.com": "github.com",
        "altssh.gitlab.com": "gitlab.com",
        "ssh.bitbucket.org": "bitbucket.org",
    ]

    /// The hosting of an origin: `github.com` of `git@github.com:o/r.git`, `https://github.com/o/r` and
    /// `ssh://git@ssh.github.com:443/o/r`, `git.home.lan:2222` of `ssh://git@git.home.lan:2222/o/r`; `nil` for a path or
    /// a file URL.
    package static func host(of origin: String) -> String? {
        if let scheme = origin.firstRange(of: "://") {
            guard origin[..<scheme.lowerBound] != "file", let url = URL(string: origin), let host = url.host() else {
                return nil
            }
            if let hosting = sshAliases[host.lowercased()] { return hosting }
            let standard = ["ssh": 22, "git": 9418, "https": 443, "http": 80][url.scheme ?? ""]
            guard let port = url.port, port != standard else { return host.lowercased() }
            return "\(host.lowercased()):\(port)"
        }
        // scp-like: `[user@]host:path`, the host without a slash before the colon.
        guard let colon = origin.firstIndex(of: ":"), !origin[..<colon].contains("/") else { return nil }
        let host = (origin[..<colon].split(separator: "@").last.map(String.init) ?? "").lowercased()
        return host.isEmpty ? nil : sshAliases[host] ?? host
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
