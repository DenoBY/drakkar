import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `workspace.*` group: the projects' workspaces on the host's machine and their settings.
///
/// The method is `workspace.<case>`; its params are the call itself. Paths are the host's.
package enum WorkspaceCall: Codable, Hashable, Sendable {
    /// The files of a project's workspace settings (``WorkspaceSettingsFiles``).
    case settingsGet(project: URL, copyListFiles: [String])
    /// Writes a project's `.drakkar/workspace/workspace.json` while it holds what the write expects; the answer is
    /// the bytes written.
    case settingsSave(project: URL, write: WorkspaceConfigWrite)

    /// The method's name.
    package var method: String {
        switch self {
        case .settingsGet: "workspace.settings.get"
        case .settingsSave: "workspace.settings.save"
        }
    }

    /// Whether the call changes the disk: it carries a `requestKey`, and the host runs it once.
    package var changesState: Bool {
        switch self {
        case .settingsSave: true
        case .settingsGet: false
        }
    }
}

/// The answer to `workspace.settings.save`.
package struct WorkspaceSettingsSaved: Codable, Hashable, Sendable {
    /// The bytes of `workspace.json` after the write, `nil` when it deleted the file.
    package var written: Data?

    package init(written: Data?) {
        self.written = written
    }
}
