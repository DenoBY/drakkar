import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Who saved what through Drakkar's tools: the yellow blocks name the agent only for the very version it saved, and
/// any later change on disk, an agent's own tools included, makes it a change from outside again.
///
/// This Mac's host writes the file too: each change is made under its ``FileLock``.
package struct AgentChangeLog: Sendable {
    private static let log = DrakkarLog(.automations)

    private let file: AutomationStateFile<AgentChanges>

    /// Takes the file in `folder`.
    package init(folder: AppSupportFolder) {
        file = SharedAutomationFiles(folder: folder.url).agentChanges
    }

    /// Returns who saved each of the versions, for those an agent saved as they are.
    ///
    /// - Parameter versions: The hash of each automation.
    /// - Returns: The authors, by automation.
    package func authors(ofAutomations versions: [UUID: String]) -> [UUID: AgentChangeAuthor] {
        file.read(log: Self.log).authors(ofAutomations: versions)
    }
}
