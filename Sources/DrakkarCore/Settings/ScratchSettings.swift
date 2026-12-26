import DrakkarModel
import Foundation

/// Where the Scratch agent runs and how much it may do.
package struct ScratchSettings: Sendable, Hashable, Codable {
    /// The name of the default folder inside Drakkar's data folder.
    package static let defaultFolderName = "scratch"

    /// The folder new sessions start in, an absolute path or one starting with `~/`; `nil` for the default
    /// folder.
    package var folder: String?
    /// The mode every start of the agent takes, resumed sessions included.
    package var permissionMode = AgentPermissionMode.Name.manual

    private enum CodingKeys: String, CodingKey {
        case folder, permissionMode
    }

    package init(folder: String? = nil, permissionMode: AgentPermissionMode.Name = .manual) {
        self.folder = folder
        self.permissionMode = permissionMode
    }

    /// Decodes the settings of any version: a value this Drakkar cannot read keeps its default.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        folder = (try? values.decodeIfPresent(String.self, forKey: .folder)) ?? nil
        let mode = (try? values.decodeIfPresent(AgentPermissionMode.Name.self, forKey: .permissionMode)) ?? .manual
        let known = AgentDefinitions.known.all.flatMap(\.permissionModes)
        permissionMode = known.contains { $0.id == mode } ? mode : .manual
    }
}
