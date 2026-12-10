import DrakkarModel
import Foundation

extension BacklogError {
    /// Why the backlog refused a change, in the words of a notice.
    var reason: String {
        switch self {
        case .noTask(let number):
            "Task #\(number) is no longer in the backlog."
        case .emptyTitle:
            "A task needs a title."
        case .notByHand:
            "A task goes in progress only through an agent."
        case .heldByWorkspace(let workspace):
            "It’s in progress in workspace \(URL(filePath: workspace.path).lastPathComponent)."
        case .notLoaded:
            "The backlog is still being read. Try again in a moment."
        }
    }
}
