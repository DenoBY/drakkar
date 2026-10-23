import DrakkarCore
import Foundation

extension AppStore {
    // MARK: - Unseen events

    /// Rings the dots of `tab` when its agent finished, needs the user or failed while the user did not
    /// see the tab: the condition of the agent notices (``isVisible(_:in:)``).
    ///
    /// The ring goes again once that agent works again: what it did before is old news then. A finish
    /// counts after work, as its notice does; what a restored session reports before its first work is
    /// old news.
    func noteUnseen(of pane: PaneModel, in tab: TabModel, of project: ProjectStore, from before: AgentStatus) {
        let after = pane.displayStatus
        if UnseenEvents.isWork(after) {
            project.forgetUnseen(of: tab, from: pane)
            return
        }
        guard let event = UnseenEvents.event(for: after), !pane.isQuietAfterRestore, !isVisible(tab, in: project)
        else { return }
        if event == .done, !before.isBusy { return }
        if event == .error, before.isFailure { return }
        project.noteUnseen(after, of: tab, from: pane)
    }

    /// Takes the ring off the tab the user now sees in front.
    func markVisibleSeen() {
        for project in projects {
            if let tab = project.activeTab, isVisible(tab, in: project) { project.markSeen(tab) }
        }
    }
}
