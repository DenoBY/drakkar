import AppKit
import DrakkarCore
import DrakkarState
import Foundation

/// Ask claude to set up: a new claude tab in the main checkout that starts with the request sent.
@MainActor
enum SetupAssistant {
    /// The request claude starts with, ending with the settings the project has now.
    ///
    /// - Parameter current: The project's workspace settings as Workspace settings show them.
    /// - Returns: The request.
    static func prompt(current: WorkspaceSettingsSnapshot) -> String {
        WorkspaceSetupGuide.request + "\n\nCurrent settings: " + settingsJSON(current)
    }

    /// `{"copy":[".env*",{"mode":"sync","path":"notes"}],"full_setup":null,"setup":null,"teardown":null}`:
    /// the arguments the tool takes, as they are now.
    private static func settingsJSON(_ current: WorkspaceSettingsSnapshot) -> String {
        let synced: [Any] = current.sync.map { ["path": $0, "mode": CopyMode.sync.rawValue] }
        let settings: [String: Any] = [
            "setup": current.setup ?? NSNull(),
            "full_setup": current.fullSetup ?? NSNull(),
            "teardown": current.teardown ?? NSNull(),
            "copy": current.copy + synced,
        ]
        let data = try? JSONSerialization.data(
            withJSONObject: settings,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Opens the tab about `project`; it takes focus like any new tab.
    ///
    /// Every Ask claude to set up comes here: from Workspace settings, New workspace and the notices. A
    /// repository of a folder of several has no window, so its tab opens in the folder's main checkout.
    static func ask(in project: ProjectStore) {
        let window = project.owner ?? project
        window.startSetupAssistant(prompt: prompt(current: project.workspaceSettings()))
    }
}
