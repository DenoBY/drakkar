import DrakkarCore
import DrakkarServices
import Foundation

extension AppStore {
    /// How many of the agents' backlog changes are kept for a click on their macOS notification.
    private static let keptBacklogNotices = 32

    /// Tells the user that the agent of `tab` changed the backlog: in a notice of the window while Drakkar is in
    /// front, else in a macOS notification.
    ///
    /// A change of the same kind from the same tab joins the notice while it is on screen, or the notification
    /// while a notice would still be: `Tasks added: 3`. An added or done task is not told while the user looks
    /// at the agent's tab, which says it; a Delete always is, for its Undo.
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
        guard !items.isEmpty, change == .deleted || !isVisible(tab, in: project) else { return }
        let now = ContinuousClock.now
        var notice: BacklogNotice
        if let index = backlogNotices.firstIndex(where: {
            $0.tabID == tab.id && $0.change == change && isOpen($0, at: now)
        }) {
            notice = backlogNotices.remove(at: index)
            notice.items += items
            notice.changedAt = now
        } else {
            notice = BacklogNotice(
                change: change,
                tabID: tab.id,
                projectRoot: (project.owner ?? project).project.root,
                place: project.toolName(of: project.workspace(of: tab)),
                items: items,
                changedAt: now
            )
        }
        notice.shownAs = nil
        if isActive, let windowID = noticeWindow(for: project) {
            let shown = shownNotice(of: notice, tabID: tab.id, windowID: windowID, lifetime: notice.lifetime)
            notice.shownAs = shown.id
            notices = Self.adding(shown, to: notices)
        } else {
            let notification = AgentNotification(
                kind: .backlog,
                tabID: tab.id.uuidString,
                title: project.noticeTitle(of: tab),
                body: notice.notificationBody,
                notice: notice.id
            )
            Task { [services] in await services.notifier.post(notification) }
        }
        backlogNotices.append(notice)
        if backlogNotices.count > Self.keptBacklogNotices {
            backlogNotices.removeFirst(backlogNotices.count - Self.keptBacklogNotices)
        }
    }

    /// True while later changes join `notice`: its notice is on screen, or, told by a macOS notification only,
    /// a notice would still be.
    private func isOpen(_ notice: BacklogNotice, at now: ContinuousClock.Instant) -> Bool {
        if let shown = notice.shownAs { return notices.contains { $0.id == shown } }
        return now < notice.changedAt + notice.lifetime
    }

    private func shownNotice(
        of notice: BacklogNotice,
        tabID: UUID,
        windowID: UUID,
        lifetime: Duration
    ) -> AgentNotice {
        AgentNotice(
            kind: .backlog,
            tabID: tabID,
            windowID: windowID,
            title: notice.title,
            body: notice.detail,
            backlog: notice,
            lifetime: lifetime
        )
    }

    /// Opens the Backlog of a backlog notice's project on the task it tells of, and removes the notice: Show and
    /// a click on it.
    package func showBacklogNotice(_ notice: AgentNotice) {
        dismissNotice(id: notice.id)
        guard let backlog = notice.backlog else { return }
        showBacklog(of: backlog)
    }

    /// Puts back the tasks an agent deleted, each where it was: Undo on the notice.
    package func undoBacklogNotice(_ notice: AgentNotice) {
        dismissNotice(id: notice.id)
        guard let shown = notice.backlog else { return }
        // The kept changes may have dropped it; the notice holds the tasks too.
        let deleted = backlogNotices.first { $0.id == shown.id } ?? shown
        backlogNotices.removeAll { $0.id == shown.id }
        guard deleted.change == .deleted, let backlog = backlogs[PathKey.normalized(deleted.projectRoot)] else {
            return
        }
        // The last deleted first: each goes back to where it stood before the ones after it were taken out.
        for item in deleted.items.reversed() {
            if let place = item.index { backlog.restore(item.task, at: place) }
        }
    }

    /// Answers a click on the macOS notification of a backlog notice: the project's Backlog on the task; after a
    /// Delete, the notice with its Undo in the window, while Undo lasts.
    ///
    /// - Returns: False when the notice is not one of this run's.
    func openBacklogNotification(_ id: UUID) -> Bool {
        guard let index = backlogNotices.firstIndex(where: { $0.id == id }) else { return false }
        showBacklog(of: backlogNotices[index])
        if backlogNotices[index].change == .deleted { showUndo(at: index) }
        return true
    }

    /// Shows in the window the Undo of the Deletes only a macOS notification told of, once Drakkar is in front
    /// again: clearing the notifications of the tab the user looks at would take that Undo away.
    func showMissedBacklogUndos() {
        for index in backlogNotices.indices where backlogNotices[index].change == .deleted {
            if backlogNotices[index].shownAs == nil { showUndo(at: index) }
        }
    }

    /// Shows the notice of a Delete with its Undo in its project's window for the time Undo has left, unless it
    /// is on screen.
    private func showUndo(at index: Int) {
        var notice = backlogNotices[index]
        guard notice.shownAs.map({ shown in notices.contains { $0.id == shown } }) != true,
            let project = project(at: notice.projectRoot), let window = window(of: project)
        else { return }
        let left = notice.changedAt + notice.lifetime - ContinuousClock.now
        guard left > .zero else { return }
        let shown = shownNotice(of: notice, tabID: notice.tabID, windowID: window.id, lifetime: left)
        notice.shownAs = shown.id
        backlogNotices[index] = notice
        notices = Self.adding(shown, to: notices)
    }

    private func showBacklog(of notice: BacklogNotice) {
        guard let project = project(at: notice.projectRoot) else { return }
        select(project)
        if let number = notice.shownTask { project.showBacklogTask(number) } else { project.show(.backlog) }
    }
}
