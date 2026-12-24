import DrakkarModel
import Foundation

extension ProjectPreferences {
    package mutating func ask(_ edits: [PendingWorkspaceCommands.Command: String?], id: UUID = UUID()) {
        let author = AgentChangeAuthor(agent: .claude, place: "drakkar · main", savedAt: Date(timeIntervalSince1970: 0))
        commandsRequest = WorkspaceCommandsChange(edits.mapValues { $0.map { .set($0) } ?? .clear }).map {
            WorkspaceCommandsRequest(id: id, by: author, $0)
        }
    }
}

extension PendingWorkspaceCommands {
    package static func moved(
        _ command: Command,
        as text: String,
        besides pending: PendingWorkspaceCommands? = nil
    ) -> PendingWorkspaceCommands? {
        PendingWorkspaceCommands(
            authors: (pending?.authors ?? [:]).merging([command: .projectFile]) { $1 },
            setup: command == .setup ? text : pending?.setup,
            teardown: command == .teardown ? text : pending?.teardown,
            fullSetup: command == .fullSetup ? text : pending?.fullSetup
        )
    }
}
