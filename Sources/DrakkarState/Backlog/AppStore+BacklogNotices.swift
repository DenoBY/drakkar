import DrakkarCore
import DrakkarServices
import Foundation

extension AppStore {
    /// Tells the user that the agent of `tab` changed the backlog, where the category's settings say.
    ///
    /// A change of the same kind from the same tab joins the notice while it is on screen: `Tasks added ×3`. It
    /// is told even while the user looks at the agent's tab: the agent's answer scrolls by, the notice says what
    /// changed in the backlog. Undo of a Delete lasts two minutes, as the user's own Delete.
    ///
    /// - Parameters:
    ///   - change: What the agent did.
    ///   - items: The tasks it did it to.
    ///   - tab: The agent's tab.
    ///   - project: The project of `tab`.
    func noteBacklog(
        _ change: BacklogNotice.Change,
        of items: [BacklogNotice.Item],
        by tab: TabModel,
        in project: ProjectStore
    ) {
        guard !items.isEmpty else { return }
        let now = noticeCenter.now
        let notice = BacklogNotice(
            change: change,
            tabID: tab.id,
            projectRoot: (project.owner ?? project).project.root,
            place: project.toolName(of: project.workspace(of: tab)),
            items: items,
            changedAt: now
        )
        noticeCenter.post(
            .backlog(notice),
            category: .projectChanged,
            from: project.noticeSource(of: tab),
            in: noticeWindow(for: project),
            actionsLastUntil: change == .deleted ? now + BacklogNotice.undoWindow : nil
        )
    }

    /// Opens the Backlog of `notice`'s project on the task it tells of: Show and a click on the notice.
    package func showBacklog(of notice: BacklogNotice) {
        guard let project = project(at: notice.projectRoot) else { return }
        select(project)
        if let number = notice.shownTask { project.showBacklogTask(number) } else { project.show(.backlog) }
    }

    /// Puts back the tasks an agent deleted, each where it was: Undo on the notice.
    package func undoBacklog(_ notice: BacklogNotice) {
        guard notice.change == .deleted, let backlog = backlogs[PathKey.normalized(notice.projectRoot)] else {
            return
        }
        // The last deleted first: each goes back to where it stood before the ones after it were taken out.
        for item in notice.items.reversed() {
            if let place = item.index { backlog.restore(item.task, at: place) }
        }
    }

    /// Opens the Backlog of a backlog notice's project on the task it tells of, and removes the notice: Show and
    /// a click on it.
    package func showBacklogNotice(_ notice: AgentNotice) {
        noticeCenter.acted(on: notice.id)
        guard let backlog = notice.backlog else { return }
        showBacklog(of: backlog)
    }

    /// Puts back the tasks an agent deleted, each where it was: Undo on the notice.
    package func undoBacklogNotice(_ notice: AgentNotice) {
        guard let shown = notice.backlog, let center = noticeCenter.notice(notice.id),
            noticeCenter.actionsLive(center)
        else { return }
        noticeCenter.acted(on: notice.id, undone: true)
        undoBacklog(shown)
    }
}
