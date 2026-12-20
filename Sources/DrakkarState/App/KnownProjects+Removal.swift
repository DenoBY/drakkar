import DrakkarModel
import DrakkarServices
import Foundation

/// A project's row taken off the list, which Undo puts back where it was and in its group.
package struct RemovedProject: Sendable, Hashable {
    /// How it went.
    package enum Kind: Sendable, Hashable {
        /// Remove from list: only the row goes.
        case list
        /// Move to Trash or Delete on <server>: ``RemovedProject/id`` names its ``TrashedProjectRecord``.
        case trash
    }

    package var id: UUID
    package var kind: Kind
    /// The row as the list had it.
    package var project: Project
    /// Where the row was in the list.
    package var index: Int
    /// `rolldrop removed from the list`.
    package var title: String
    /// `The folder stays; Open folder brings it back.`; empty for none.
    package var detail: String
}

/// Remove from list: the row goes, the folder and everything Drakkar keeps of it stay.
extension KnownProjects {
    /// How long the Undo of Remove from list lasts, in the history once its notice is gone.
    static let listRemovalUndo: Duration = .seconds(120)

    /// Drops a project from the Welcome list, closing it first when it is open; its folder, sessions, saved tabs,
    /// Backlog and review notes stay, so Open folder brings it back whole.
    ///
    /// - Parameters:
    ///   - root: The project's root.
    ///   - window: Where its notice with Undo shows; `nil` for the window in front.
    /// - Returns: The removal, `nil` when the list has no project at `root`.
    @discardableResult
    package func removeKnownProject(_ root: URL, noticeIn window: NoticeWindow? = nil) -> RemovedProject? {
        let key = PathKey.normalized(root)
        guard let index = all.firstIndex(where: { PathKey.normalized($0.root) == key }) else { return nil }
        // Its tab closes as the title bar's × does: its layout is kept, which Open folder brings back.
        if let open = delegate?.project(at: root) { delegate?.closeProject(open) }
        let project = all.remove(at: index)
        scheduleSave()
        let removed = RemovedProject(
            id: UUID(),
            kind: .list,
            project: project,
            index: index,
            title: "\(project.name) removed from the list",
            detail: "The folder stays; Open folder brings it back."
        )
        noticeCenter.post(
            .projectRemoved(removed),
            category: nil,
            in: window ?? delegate?.appNoticeWindow,
            actionsLastUntil: noticeCenter.clock.now() + Self.listRemovalUndo
        )
        return removed
    }

    /// Puts `project` back into the list at `index`, in its group; a project listed again meanwhile stays as it is.
    func putBack(_ project: Project, at index: Int) {
        guard knownProject(at: project.root) == nil else { return }
        if let group = project.group, !groups.contains(where: { $0.name == group }) {
            groups.append(ProjectGroup(name: group))
        }
        all.insert(project, at: min(max(0, index), all.count))
        scheduleSave()
    }
}
