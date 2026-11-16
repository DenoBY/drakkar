import DrakkarModel
import Foundation

/// Who reaches which connections.
///
/// Access is only ever given: a connection goes to the agents of the projects and of Scratch that it or its folder is
/// bound to (``ConnectionBinding``), and to the automations that turn it on. An automation may turn on only what is
/// bound to no one or to its own project.
package enum ConnectionReach: Sendable, Hashable {
    /// The user in Settings, and the agent of Scratch as it looks after every automation: every connection.
    case everything
    /// An automation of the project at this folder, `nil` for one of no project, and an agent of that project as it
    /// looks after the project's automations: what is bound to no one, or to that project among others.
    case project(String?)
    /// An agent at work, of a project or of Scratch: only what is bound to it.
    case agent(ConnectionTarget)

    /// Returns the reach of automations of the project at `root`.
    package static func project(at root: URL) -> ConnectionReach {
        .project(key(root.path(percentEncoded: false)))
    }

    /// Returns `path` as bindings compare it: without a `/` at its end, `nil` for an empty one.
    package static func key(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let standard = URL(filePath: trimmed, directoryHint: .isDirectory).standardized.path(percentEncoded: false)
        return standard.count > 1 && standard.hasSuffix("/") ? String(standard.dropLast()) : standard
    }

    /// Whether this reaches a connection bound as `binding`, its folder's binding in it.
    package func reaches(_ binding: ConnectionBinding) -> Bool {
        switch self {
        case .everything:
            return true
        case .project(let own):
            guard !binding.isEmpty else { return true }
            return own.map { binding.includes(.project($0), by: Self.key) } ?? false
        case .agent(let target):
            return binding.includes(target, by: Self.key)
        }
    }
}

/// What the user bound, as the copy of allowed connections keeps it.
package struct ConnectionBindings: Sendable, Hashable {
    /// By folder: everything in the folder, also what is filed there later, goes to these agents.
    package var folders: [String: ConnectionBinding]
    /// By connection: these agents beside its folder's.
    package var connections: [String: ConnectionBinding]

    package init(folders: [String: ConnectionBinding] = [:], connections: [String: ConnectionBinding] = [:]) {
        self.folders = folders.filter { !$0.value.isEmpty }
        self.connections = connections.filter { !$0.value.isEmpty }
    }

    package var isEmpty: Bool { folders.isEmpty && connections.isEmpty }

    /// The binding of the folder `name`.
    package func folder(_ name: String) -> ConnectionBinding {
        folders[name] ?? .none
    }

    /// The connection's own binding, without its folder's.
    package func own(_ name: String) -> ConnectionBinding {
        connections[name] ?? .none
    }

    /// Who gets the connection `name`: its folder's agents and its own.
    package func binding(of name: String) -> ConnectionBinding {
        let folder = ConnectionName.folder(of: name).map(self.folder) ?? .none
        return folder.union(own(name))
    }

    /// The bindings with the folder `name` bound as `binding`.
    package func binding(folder name: String, to binding: ConnectionBinding) -> ConnectionBindings {
        var folders = self.folders
        folders[name] = binding
        return ConnectionBindings(folders: folders, connections: connections)
    }

    /// The bindings with the connection `name` bound as `binding`, its folder's aside.
    package func binding(connection name: String, to binding: ConnectionBinding) -> ConnectionBindings {
        var connections = self.connections
        connections[name] = binding
        return ConnectionBindings(folders: folders, connections: connections)
    }

    /// The bindings after connections and folders took new names; a folder's goes with its new name.
    package func renamed(connections renames: [ConnectionRename], folder: ConnectionRename? = nil) -> ConnectionBindings
    {
        var connections = self.connections
        let moved = renames.compactMap { rename in connections.removeValue(forKey: rename.from).map { (rename.to, $0) }
        }
        for (name, binding) in moved { connections[name] = binding }
        var folders = self.folders
        if let folder, let binding = folders.removeValue(forKey: folder.from) { folders[folder.to] = binding }
        return ConnectionBindings(folders: folders, connections: connections)
    }

    /// The bindings without those of the folder and of the connection given.
    package func removing(folder: String? = nil, connection: String? = nil) -> ConnectionBindings {
        var folders = self.folders
        var connections = self.connections
        if let folder { folders[folder] = nil }
        if let connection { connections[connection] = nil }
        return ConnectionBindings(folders: folders, connections: connections)
    }

    /// The bindings with each root written as ``ConnectionReach/key(_:)`` writes it.
    package var keyed: ConnectionBindings {
        func keyed(_ binding: ConnectionBinding) -> ConnectionBinding {
            ConnectionBinding(projects: binding.projects.compactMap(ConnectionReach.key), scratch: binding.scratch)
        }
        return ConnectionBindings(folders: folders.mapValues(keyed), connections: connections.mapValues(keyed))
    }
}

extension ConnectionBinding {
    /// The binding with each root written as ``ConnectionReach/key(_:)`` writes it.
    package var keyed: ConnectionBinding {
        ConnectionBinding(projects: projects.compactMap(ConnectionReach.key), scratch: scratch)
    }
}

extension ConnectionBindings: Codable {
    private enum CodingKeys: String, CodingKey {
        case folders, connections
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            folders: try container.decodeIfPresent([String: ConnectionBinding].self, forKey: .folders) ?? [:],
            connections: try container.decodeIfPresent([String: ConnectionBinding].self, forKey: .connections) ?? [:]
        )
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !folders.isEmpty { try container.encode(folders, forKey: .folders) }
        if !connections.isEmpty { try container.encode(connections, forKey: .connections) }
    }
}

extension ConnectionsSnapshot {
    /// Who gets the connection `name`: its folder's agents and its own.
    package func binding(of name: String) -> ConnectionBinding {
        bindings.binding(of: name)
    }

    /// Whether `reach` reaches the folder `name`, as it takes what is filed there.
    package func reaches(folder name: String, as reach: ConnectionReach) -> Bool {
        reach.reaches(bindings.folder(name))
    }

    /// Whether `reach` reaches the connection `name`.
    package func reaches(_ name: String, as reach: ConnectionReach) -> Bool {
        reach.reaches(binding(of: name))
    }

    /// Who keeps the connection `name` from `reach`: its binding, `nil` when `reach` reaches it.
    package func boundElsewhere(_ name: String, against reach: ConnectionReach) -> ConnectionBinding? {
        let binding = binding(of: name)
        return reach.reaches(binding) ? nil : binding
    }

    /// The first connection an automation of `projectPath` takes, a tool of it or itself as a secret, that is bound
    /// only to others, and who it is bound to.
    ///
    /// - Parameters:
    ///   - tools: The automation's tools, such as `primrose.landing.exec` or `secret(ZABBIX_TOKEN)`.
    ///   - projectPath: The automation's project, `nil` for none.
    /// - Returns: The connection and its binding, `nil` when it may take all of them.
    package func unreachable(
        tools: [String],
        projectPath: String?
    ) -> (connection: String, binding: ConnectionBinding)? {
        let reach = ConnectionReach.project(projectPath)
        for name in connectionNames(ofTools: tools) {
            if let binding = boundElsewhere(name, against: reach) { return (name, binding) }
        }
        return nil
    }

    /// The plain secrets that go in the same variable as the plain secret `name` for some agents, each with the agents
    /// they clash for: those agents get neither.
    package func envClashes(of name: String) -> [(other: String, agents: ConnectionBinding)] {
        let variable = ConnectionEnv.variable(of: name)
        let own = binding(of: name).keyed
        return shownConnections.compactMap { other in
            guard other.kind == .secret, other.name != name, ConnectionEnv.variable(of: other.name) == variable else {
                return nil
            }
            let theirs = binding(of: other.name).keyed
            let shared = ConnectionBinding(
                projects: own.projects.intersection(theirs.projects),
                scratch: own.scratch && theirs.scratch
            )
            return shared.isEmpty ? nil : (other.name, shared)
        }
    }

    /// The plain secrets with their bindings, for picking what an agent gets (``ConnectionEnv``).
    package var envSecrets: [ConnectionEnv.Secret] {
        entries.compactMap { entry in
            guard entry.allowed?.kind == .secret else { return nil }
            return ConnectionEnv.Secret(connection: entry.name, binding: binding(of: entry.name))
        }
    }

    /// The connections `tools` turn on, a tool of each or a secret, each once in their order; Drakkar's own left out.
    package func connectionNames(ofTools tools: [String]) -> [String] {
        let folders = folderNames.union(bindings.folders.keys)
        var names: [String] = []
        for tool in tools {
            let name: String
            switch AutomationToolName(tool, folders: folders) {
            case .server(let server, _)?: name = server
            case .secret(let secret)?: name = secret
            default: continue
            }
            guard name != AutomationInboxTools.serverName, !names.contains(name) else { continue }
            names.append(name)
        }
        return names
    }
}
