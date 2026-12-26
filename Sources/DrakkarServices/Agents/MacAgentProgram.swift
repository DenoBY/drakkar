import DrakkarModel
import Foundation

package struct MacAgentProgram: Sendable, Hashable {
    package var version: AgentVersion
    package var folder: URL

    package init(version: AgentVersion, folder: URL) {
        self.version = version
        self.folder = folder
    }
}
