#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Who reaches which connections.
///
/// Access is only ever given, by one rule for agents and automations: one of a project gets what it or its folder is
/// bound to (``ConnectionBinding``), one of no project gets every connection. An automation takes only what it turns
/// on.
package enum ConnectionReach: Sendable, Hashable {
    /// The user in Settings, and the agent of Scratch as it looks after every automation: every connection.
    case everything
    /// An automation of the project at this folder, only what is bound to that project among others; `nil` for one of
    /// no project, every connection.
    case project(String?)
    /// An agent at work: of a project, only what is bound to it; of Scratch, every connection.
    case agent(ConnectionTarget)
    /// An agent of the project at this folder as it files a connection: folders bound to no one or to that project,
    /// not to all projects, as what it files would go to every agent.
    case filing(String)

    /// Returns where an agent of the project at `root` files a connection.
    package static func filing(at root: URL) -> ConnectionReach {
        .filing(key(root.path(percentEncoded: false)) ?? "")
    }

    /// Returns `path` as bindings compare it: without a `/` at its end, `nil` for an empty one.
    package static func key(_ path: String) -> String? {
        let trimmed = path.trimming(.whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return PathKey.standard(trimmed)
    }

    /// Whether this reaches a connection bound as `binding`, its folder's binding in it.
    package func reaches(_ binding: ConnectionBinding) -> Bool {
        switch self {
        case .everything:
            return true
        case .project(let own):
            return own.map { binding.includes(.project($0), by: Self.key) } ?? true
        case .agent(let target):
            return binding.includes(target, by: Self.key)
        case .filing(let own):
            return binding.isEmpty || !binding.allProjects && binding.includes(.project(own), by: Self.key)
        }
    }
}

/// Another plain secret that goes in the same variable as one, and the agents that get neither.
package struct ConnectionEnvClash: Sendable, Hashable {
    /// The other secret's full name.
    package var other: String
    /// The projects both are bound to, their roots as ``ConnectionReach/key(_:)`` writes them.
    package var binding: ConnectionBinding
    /// Whether Scratch, which gets every secret its variable lets in, gets neither.
    package var scratch: Bool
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
        // A binding left under a name taken anew was of another connection.
        for rename in renames { connections[rename.to] = nil }
        for (name, binding) in moved { connections[name] = binding }
        var folders = self.folders
        if let folder { folders[folder.to] = folders.removeValue(forKey: folder.from) }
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
        keyed(by: ConnectionReach.key)
    }

    /// The bindings with each root written by `key`; one it writes as `nil` goes.
    package func keyed(by key: (String) -> String?) -> ConnectionBindings {
        ConnectionBindings(
            folders: folders.mapValues { $0.keyed(by: key) },
            connections: connections.mapValues { $0.keyed(by: key) }
        )
    }
}

extension ConnectionBinding {
    /// The binding with each root written as ``ConnectionReach/key(_:)`` writes it.
    package var keyed: ConnectionBinding {
        keyed(by: ConnectionReach.key)
    }

    /// The binding with each root written by `key`; one it writes as `nil` goes.
    package func keyed(by key: (String) -> String?) -> ConnectionBinding {
        ConnectionBinding(projects: projects.compactMap(key), allProjects: allProjects)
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

    /// The first connection an automation of `projectPath` takes, a tool of it or itself as a secret, that is not bound
    /// to its project.
    ///
    /// One that is not there is left out.
    ///
    /// - Parameters:
    ///   - tools: The automation's tools, such as `primrose.landing.exec` or `secret(ZABBIX_TOKEN)`.
    ///   - projectPath: The automation's project, `nil` for none.
    /// - Returns: The connection and who it is bound to, no one or other projects; `nil` when it may take all of them.
    package func unreachable(
        tools: [String],
        projectPath: String?
    ) -> (connection: String, binding: ConnectionBinding)? {
        let reach = ConnectionReach.project(projectPath)
        // One that is not there is no one's yet: its absence has words of its own.
        for name in connectionNames(ofTools: tools) where entry(named: name) != nil {
            if let binding = boundElsewhere(name, against: reach) { return (name, binding) }
        }
        return nil
    }

    /// The plain secrets that go in the same variable as the plain secret `name` for some agents, each with the agents
    /// they clash for: those agents get neither.
    ///
    /// - Parameter name: The plain secret.
    /// - Returns: Each other secret with who gets neither.
    package func envClashes(of name: String) -> [ConnectionEnvClash] {
        let variable = ConnectionEnv.variable(of: name)
        let scratch = ConnectionEnv.reachesScratch(variable)
        let own = binding(of: name).keyed
        return shownConnections.compactMap { other in
            guard other.kind == .secret, other.name != name, ConnectionEnv.variable(of: other.name) == variable else {
                return nil
            }
            let shared = own.intersection(binding(of: other.name).keyed)
            return shared.isEmpty && !scratch
                ? nil : ConnectionEnvClash(other: other.name, binding: shared, scratch: scratch)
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
