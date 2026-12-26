import DrakkarModel
import Foundation

/// Where the agents of Scratch run and how much each may do.
package struct ScratchSettings: Sendable, Hashable, Codable {
    /// The name of the default folder inside Drakkar's data folder.
    package static let defaultFolderName = "scratch"

    /// The folder new sessions start in, an absolute path or one starting with `~/`; `nil` for the default
    /// folder.
    package var folder: String?
    private var permissionModes: [AgentKind: AgentPermissionMode.Name] = [:]

    private enum CodingKeys: String, CodingKey {
        case folder, permissionModes
    }

    package init(folder: String? = nil, permissionModes: [AgentKind: AgentPermissionMode.Name] = [:]) {
        self.folder = folder
        self.permissionModes = permissionModes
    }

    package subscript(permissionModeOf agent: AgentKind) -> AgentPermissionMode.Name {
        get { permissionModes[agent] ?? .manual }
        set { permissionModes[agent] = newValue }
    }

    /// Decodes the settings of any version: a value this Drakkar cannot read keeps its default.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        folder = (try? values.decodeIfPresent(String.self, forKey: .folder)) ?? nil
        let modes = (try? values.decodeIfPresent([String: JSONValue].self, forKey: .permissionModes)) ?? [:]
        for agent in AgentKind.agents {
            guard let name = modes[agent.rawValue]?.stringValue.map(AgentPermissionMode.Name.init) else { continue }
            if agent.permissionModes.contains(where: { $0.id == name }) { permissionModes[agent] = name }
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(folder, forKey: .folder)
        let modes = permissionModes.map { ($0.key.rawValue, $0.value) }
        try values.encode(Dictionary(uniqueKeysWithValues: modes), forKey: .permissionModes)
    }
}
