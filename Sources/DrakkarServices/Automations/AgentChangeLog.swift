import DrakkarCore
import DrakkarModel
import Foundation

/// What `agent-changes.json` holds: which agent saved which version, through Drakkar's tools.
///
/// It lives outside the automations' folders on purpose: what can write a file of a folder must not be able to name an
/// author for it. Only the app writes it, and only when one of its tools saved. It allows nothing.
private struct AgentChanges: Codable, Sendable {
    struct Saved: Codable, Sendable, Hashable {
        /// The version saved: an automation's hash, a digest of a connection's settings.
        var version: String
        var author: AgentChangeAuthor
    }

    var version = 1
    /// By the automation's id in lowercase; one version each, the last one an agent saved.
    var automations: [String: Saved] = [:]
    /// By the connection's name.
    var connections: [String: Saved] = [:]
}

/// Who saved what through Drakkar's tools: the yellow blocks name the agent only for the very version it saved, and
/// any later change on disk, an agent's own tools included, makes it a change from outside again.
package struct AgentChangeLog: Sendable {
    private let file: AutomationStateFile<AgentChanges>

    /// Takes the file in `folder`.
    package init(folder: AppSupportFolder) {
        file = AutomationStateFile(url: folder.file("agent-changes.json"), empty: AgentChanges())
    }

    /// Notes that an agent saved version `hash` of the automation `id`.
    ///
    /// - Parameters:
    ///   - id: The automation.
    ///   - hash: The folder's hash after the save.
    ///   - author: The agent.
    ///   - known: The automations there are, so a gone one's note goes.
    /// - Throws: `PersistenceError.writeFailed`.
    package func noteSave(
        ofAutomation id: UUID,
        hash: String,
        by author: AgentChangeAuthor,
        known: Set<UUID>
    ) throws(PersistenceError) {
        let kept = Set(known.map { $0.uuidString.lowercased() })
        try file.update { changes in
            changes.automations = changes.automations.filter { kept.contains($0.key) }
            changes.automations[id.uuidString.lowercased()] = .init(version: hash, author: author)
        }
    }

    /// Notes that an agent saved `connection` as it is.
    ///
    /// - Parameters:
    ///   - connection: The settings it saved.
    ///   - author: The agent.
    ///   - known: The connections there are, so a gone one's note goes.
    /// - Throws: `PersistenceError.writeFailed`.
    package func noteSave(
        of connection: Connection,
        by author: AgentChangeAuthor,
        known: Set<String>
    ) throws(PersistenceError) {
        try file.update { changes in
            changes.connections = changes.connections.filter { known.contains($0.key) }
            changes.connections[connection.name] = .init(version: Self.digest(of: connection), author: author)
        }
    }

    /// Moves the note on a renamed connection to its new name, if the agent's version is what was renamed.
    ///
    /// - Parameters:
    ///   - connection: The settings under the old name, as they were renamed.
    ///   - newName: The new name.
    /// - Throws: `PersistenceError.writeFailed`.
    package func noteRename(of connection: Connection, to newName: String) throws(PersistenceError) {
        try file.update { changes in
            // A note left under the new name was for another connection.
            changes.connections[newName] = nil
            guard let note = changes.connections.removeValue(forKey: connection.name),
                note.version == Self.digest(of: connection)
            else { return }
            let renamed = Connection(name: newName, kind: connection.kind)
            changes.connections[newName] = .init(version: Self.digest(of: renamed), author: note.author)
        }
    }

    /// Returns who saved each of the versions, for those an agent saved as they are.
    ///
    /// - Parameter versions: The hash of each automation.
    /// - Returns: The authors, by automation.
    package func authors(ofAutomations versions: [UUID: String]) -> [UUID: AgentChangeAuthor] {
        let saved = file.read().automations
        return versions.reduce(into: [:]) { authors, version in
            guard let note = saved[version.key.uuidString.lowercased()], note.version == version.value else { return }
            authors[version.key] = note.author
        }
    }

    /// Returns who saved each of the connections, for those an agent saved as they are.
    ///
    /// - Parameter connections: The settings the file holds.
    /// - Returns: The authors, by connection.
    package func authors(ofConnections connections: [Connection]) -> [String: AgentChangeAuthor] {
        let saved = file.read().connections
        return connections.reduce(into: [:]) { authors, connection in
            guard let note = saved[connection.name], note.version == Self.digest(of: connection) else { return }
            authors[connection.name] = note.author
        }
    }

    /// A digest of the settings: they can hold what was pasted, so they aren't copied here.
    private static func digest(of connection: Connection) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return ((try? encoder.encode(connection)) ?? Data()).sha256Hex
    }
}
