import DrakkarCore
import Foundation

extension AppStore {
    // MARK: - Unseen events

    /// Rings the dots of `tab` when its agent finished, needs the user or failed while the user did not
    /// see the tab: the condition of the agent notices (``isVisible(_:in:)``).
    ///
    /// A finish counts after work, as its notice does; what a restored session reports before its first
    /// work is old news.
    func noteUnseen(of pane: PaneModel, in tab: TabModel, of project: ProjectStore, from before: AgentStatus) {
        let after = pane.displayStatus
        guard let event = UnseenEvents.event(for: after), !pane.isQuietAfterRestore, !isVisible(tab, in: project)
        else { return }
        if event == .done, !before.isBusy { return }
        if event == .error, before.isFailure { return }
        project.noteUnseen(after, of: tab)
    }

    /// True when the user looks at `copy` in Review: Drakkar in front, its window key, the project shown
    /// in Review on that copy.
    package func isReviewing(_ copy: WorkspaceModel, in project: ProjectStore) -> Bool {
        guard isActive, let window = window(of: project), window.id == keyWindowID,
            window.selectedProject === project, project.mode == .review
        else { return false }
        return project.review?.target === copy
    }

    /// Rings the dots of the agents' copies whose subagent finished, unless the user looks at one in Review.
    func noteFinishedSubagents(in copies: [WorkspaceModel], of project: ProjectStore) {
        for copy in copies where !isReviewing(copy, in: project) {
            project.noteUnseenFinish(in: copy)
        }
    }

    /// Takes the ring off what the user now sees: the tab in front, the copy in Review.
    func markVisibleSeen() {
        for project in projects {
            if let tab = project.activeTab, isVisible(tab, in: project) { project.markSeen(tab) }
            if let copy = project.review?.target, isReviewing(copy, in: project) { project.markSeen(copy: copy) }
        }
    }
}
