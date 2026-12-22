import DrakkarCore
import DrakkarModel
import Foundation

package enum ConnectionForm {
    package enum Reading: Equatable {
        case empty
        case problem(ConnectionConfigError)
        case servers([Connection], secrets: [String])
    }

    package static func read(_ text: String, naming: ConnectionNaming) -> Reading {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        let servers: [Connection]
        do throws(ConnectionConfigError) {
            servers = try Connection.parseMCPServers(text)
        } catch {
            return .problem(error)
        }
        for server in servers {
            guard let problem = naming.problem(server.name, kind: server.kind) else { continue }
            let isTaken = if case .connectionExists = problem { true } else { false }
            return .problem(
                ConnectionConfigError(
                    message: "Couldn’t add: \(problem)",
                    fix: isTaken
                        ? "Use another name in the JSON, or change that connection in its panel."
                        : "Use another name in the JSON."
                )
            )
        }
        var seen = Set<String>()
        let secrets = servers.flatMap(\.secretNames).filter { seen.insert($0).inserted }
        return .servers(servers, secrets: secrets)
    }

    /// Why the name typed for an SSH connection can't be used, `nil` when it can or is empty.
    package static func serverNameProblem(_ name: String, naming: ConnectionNaming) -> ConnectionConfigError? {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let slug = FlowSlug.make(from: name, fallback: "server", reserved: [])
        return takenProblem(naming.problem(slug, kind: .ssh(SSHServer(host: "", user: "", key: .stored))))
    }

    /// Why the name typed for a plain secret can't be used, `nil` when it can or is empty.
    package static func secretNameProblem(_ name: String, naming: ConnectionNaming) -> ConnectionConfigError? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        guard SecretReference.isValidName(name) else {
            return ConnectionConfigError(
                message: "Couldn’t add: this name cannot be an env name",
                fix: "Use letters, digits and _."
            )
        }
        return takenProblem(naming.problem(name, kind: .secret))
    }

    private static func takenProblem(_ problem: ConnectionNameProblem?) -> ConnectionConfigError? {
        guard let problem else { return nil }
        return ConnectionConfigError(message: "Couldn’t add: \(problem)", fix: "Use another name.")
    }
}

/// What a new or renamed connection's name is checked against: the other connections and the folders.
package struct ConnectionNaming {
    package var connections: [Connection] = []
    package var folders: [String] = []
    /// The folder a new connection goes to, `nil` for the top level.
    package var folder: String?

    /// The connections and folders `snapshot` shows, the connection `renaming` left out.
    package init(snapshot: ConnectionsSnapshot, renaming: String? = nil, folder: String? = nil) {
        connections = snapshot.shownConnections.filter { $0.name != renaming }
        folders = snapshot.folders.map(\.name)
        self.folder = folder
    }

    package init(connections: [Connection] = [], folders: [String] = [], folder: String? = nil) {
        self.connections = connections
        self.folders = folders
        self.folder = folder
    }

    /// Why `name`, a full name outside a folder and a short one in ``folder``, can't be taken by a connection of
    /// `kind`.
    package func problem(_ name: String, kind: ConnectionKind) -> ConnectionNameProblem? {
        ConnectionName.problem(
            naming: ConnectionName.full(name, in: folder),
            kind: kind,
            among: connections,
            folders: folders
        )
    }
}

extension SSHServer {
    /// `user@host`, with the port unless it is SSH's own or `withPort` asks for it.
    package func address(withPort: Bool = false) -> String {
        "\(user)@\(host)\(port == 22 && !withPort ? "" : ":\(port)")"
    }
}
