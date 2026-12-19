import DrakkarModel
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

    /// Tells the user that the agent of Scratch changed the backlog of the project at `root`, open or not.
    ///
    /// - Parameters:
    ///   - change: What the agent did.
    ///   - items: The tasks it did it to.
    ///   - agent: The agent.
    ///   - root: The project's root.
    func noteBacklogFromScratch(
        _ change: BacklogNotice.Change,
        of items: [BacklogNotice.Item],
        agent: AgentKind,
        root: URL
    ) {
        guard !items.isEmpty else { return }
        let now = noticeCenter.now
        let notice = BacklogNotice(
            change: change,
            tabID: NoticeSource.scratchTab,
            projectRoot: root,
            place: ScratchStore.name,
            items: items,
            changedAt: now
        )
        noticeCenter.post(
            .backlog(notice),
            category: .projectChanged,
            from: .scratch(agent: agent),
            in: appNoticeWindow,
            actionsLastUntil: change == .deleted ? now + BacklogNotice.undoWindow : nil
        )
    }

    /// Opens the Backlog of the notice's project on the task it tells of: Show and a click on the notice.
    package func showBacklog(of notice: BacklogNotice) {
        guard let project = project(at: notice.projectRoot) else { return }
        select(project)
        let view = project.viewState
        if let number = notice.shownTask { view.showBacklogTask(number) } else { view.show(.backlog) }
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

    /// Puts back `task`, which the user deleted in the Backlog of the project at `root`, where it stood: Undo
    /// on its notice.
    package func restoreTask(_ task: BacklogTask, at index: Int, inBacklogOf root: URL) {
        backlogs[PathKey.normalized(root)]?.restore(task, at: index)
    }
}
