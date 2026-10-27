import DrakkarCore
import DrakkarServices
import Foundation

extension AgentWorkspaceBroker {
    /// `delete_workspace`: Review's Delete of one workspace of the caller's project, without a merge, for
    /// an agent the user asked to delete it.
    ///
    /// An agent in a workspace deletes its own and its child workspaces; the main checkout's agent deletes
    /// any workspace of the project. The answer says what went or why nothing did; the user sees Review's
    /// notices, with Undo.
    func deleteWorkspace(_ arguments: [String: LSPAny], for info: AgentInfo, agentID: String) async -> MCPToolResult {
        if Self.rootProjects(of: info.project) != nil { return Self.notYetInSeveral("delete workspaces") }
        let workspace: WorkspaceModel
        switch target(of: arguments, for: info, to: .delete) {
        case .workspace(let found): workspace = found
        case .refused(let error): return error
        }
        guard let review = app?.reviews?.presentedStore(for: info.project) ?? info.project.review else {
            return .error("Drakkar's Review is not ready yet. Try again in a few seconds.")
        }
        let deletion = await review.deleteForAgent(workspace, caller: agentID)
        let isError = if case .refused = deletion.outcome { true } else { false }
        return MCPToolResult(text: Self.text(of: deletion), isError: isError)
    }

    /// The answer to `delete_workspace`.
    static func text(of deletion: AgentDelete) -> String {
        let name = deletion.workspace
        let branch = deletion.keptBranch.map { " Its branch \($0) stays, as Drakkar's settings say." } ?? ""
        let with = deletion.keptBranch == nil ? " with its branch" : ""
        switch deletion.outcome {
        case .refused(let reason):
            return "Not deleted: \(reason)"
        case .deletesAfterTurn:
            return "\(name) is deleted\(with) when this turn ends.\(branch)"
        case .deleted:
            let minutes = Int(TrashKeeper.undoWindow.components.seconds / 60)
            var lines = [
                "Deleted \(name)\(with); the user can undo it in Drakkar for "
                    + ReviewNaming.plural(minutes, "minute", "minutes") + ".\(branch)"
            ]
            if !deletion.stopped.isEmpty {
                lines.append(
                    "Stopped what agents left running in it: " + deletion.stopped.joined(separator: ", ") + "."
                )
            }
            if !deletion.stillRunning.isEmpty {
                lines.append(
                    "Did not stop, and runs on in Drakkar's trash: " + deletion.stillRunning.joined(separator: ", ")
                        + "."
                )
            }
            return lines.joined(separator: "\n")
        }
    }
}
