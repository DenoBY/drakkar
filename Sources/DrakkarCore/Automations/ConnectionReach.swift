import DrakkarModel
import Foundation

/// Whose connections these are: a folder bound to a project is there only for that project's agents and automations.
package enum ConnectionReach: Sendable, Hashable {
    /// The user in Settings and the agent of Scratch: every connection.
    case everything
    /// An agent or an automation of the project at this folder, `nil` for an automation of no project, which reaches
    /// only what every project shares.
    case project(String?)

    /// Returns the reach of the project at `root`.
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

    /// Whether this reaches a folder bound to each of `projects`: one bound to none is shared, one bound to a project
    /// is that project's alone, and one two files bind differently is nobody's until the user binds it again.
    package func reaches(boundTo projects: [String]) -> Bool {
        switch self {
        case .everything:
            return true
        case .project(let own):
            let bound = Set(projects.compactMap(Self.key))
            return bound.isEmpty || (own.flatMap(Self.key).map { bound == [$0] } ?? false)
        }
    }
}

extension ConnectionsSnapshot {
    /// The project the folder `name` is bound to as the page shows it: what the user allowed, else what
    /// `connections.json` says; `nil` for a shared folder.
    package func project(ofFolder name: String) -> String? {
        allowedProjects[name] ?? folders.first { $0.name == name }?.project
    }

    /// The projects either file binds the folder `name` to.
    package func bindings(ofFolder name: String) -> [String] {
        [allowedProjects[name], folders.first { $0.name == name }?.project].compactMap(\.self)
    }

    /// Whether `reach` reaches the folder `name`.
    package func reaches(folder name: String, as reach: ConnectionReach) -> Bool {
        reach.reaches(boundTo: bindings(ofFolder: name))
    }

    /// Whether `reach` reaches the connection `name`: one outside folders always, one in a folder as the folder.
    package func reaches(_ name: String, as reach: ConnectionReach) -> Bool {
        ConnectionName.folder(of: name).map { reaches(folder: $0, as: reach) } ?? true
    }

    /// The project that keeps the connection `name` from `reach`, `nil` when `reach` reaches it.
    package func boundProject(of name: String, against reach: ConnectionReach) -> String? {
        guard !reaches(name, as: reach), let folder = ConnectionName.folder(of: name) else { return nil }
        return project(ofFolder: folder)
    }

    /// The first connection an automation of `projectPath` takes, by its tools or `secret_from`, that its project
    /// doesn't reach, and the project it is bound to.
    ///
    /// - Parameters:
    ///   - tools: The automation's tools, such as `primrose.landing.exec`.
    ///   - secretFrom: The connection whose secrets its scripts get.
    ///   - projectPath: The automation's project, `nil` for none.
    /// - Returns: The connection and the project, `nil` when it reaches all of them.
    package func unreachable(
        tools: [String],
        secretFrom: String?,
        projectPath: String?
    ) -> (connection: String, project: String)? {
        let reach = ConnectionReach.project(projectPath)
        let folders = folderNames.union(allowedProjects.keys)
        var names: [String] = []
        for tool in tools {
            guard case .server(let server, _)? = AutomationToolName(tool, folders: folders) else { continue }
            names.append(server)
        }
        if let secretFrom { names.append(secretFrom) }
        for name in names {
            if let project = boundProject(of: name, against: reach) { return (name, project) }
        }
        return nil
    }
}
