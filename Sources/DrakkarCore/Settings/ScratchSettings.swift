import Foundation

/// How much an agent may do without asking.
///
/// What the agent's own settings allow or refuse applies in every mode.
package enum AgentPermissionMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// Asks before edits and commands.
    case manual
    /// Edits files and runs common file commands without asking.
    case acceptEdits
    /// A safety check reviews each action instead of the user.
    case auto
    /// Never asks: anything not already allowed is refused.
    case dontAsk
    /// Reads and proposes changes, edits nothing until approved.
    case plan
    /// Skips prompts and safety checks.
    case bypassPermissions
}

/// Where the Scratch agent runs and how much it may do.
package struct ScratchSettings: Sendable, Hashable, Codable {
    /// The name of the default folder inside Drakkar's data folder.
    package static let defaultFolderName = "scratch"

    /// The folder new sessions start in, an absolute path or one starting with `~/`; `nil` for the default
    /// folder.
    package var folder: String?
    /// The mode every start of the agent takes, resumed sessions included.
    package var permissionMode = AgentPermissionMode.manual

    private enum CodingKeys: String, CodingKey {
        case folder, permissionMode
    }

    package init(folder: String? = nil, permissionMode: AgentPermissionMode = .manual) {
        self.folder = folder
        self.permissionMode = permissionMode
    }

    /// Decodes the settings of any version: a value this Drakkar cannot read keeps its default.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        folder = (try? values.decodeIfPresent(String.self, forKey: .folder)) ?? nil
        permissionMode = (try? values.decodeIfPresent(AgentPermissionMode.self, forKey: .permissionMode)) ?? .manual
    }
}
