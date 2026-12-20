import DrakkarModel
import Foundation

extension AppStore {
    /// Rings the dots of `tab` when its agent finished, needs the user or failed while the user did not
    /// see the tab: the condition of the agent notices (``isVisible(_:in:)``).
    ///
    /// The ring goes again once that agent works again: what it did before is old news then. A needs you goes as soon
    /// as the agent no longer needs the user, the user's answer or not. A finish counts after work, as its notice does;
    /// what a restored session reports before its first work, and what a host told before the window followed it, is
    /// old news.
    func noteUnseen(of pane: PaneModel, in tab: TabModel, of project: ProjectStore, from before: AgentStatus) {
        guard !agentRuns.takesEarlierNotice else { return }
        let after = pane.displayStatus
        if UnseenEvents.isWork(after) {
            project.forgetUnseen(of: tab, from: pane)
            return
        }
        if after != .needsYou { project.forgetUnseen(of: tab, from: pane, only: .needsYou) }
        guard UnseenEvents.event(for: after, from: before) != nil, !pane.isQuietAfterRestore,
            !isVisible(tab, in: project)
        else { return }
        project.noteUnseen(after, of: tab, from: pane)
    }

    /// Takes the ring off the tab the user now sees in front.
    func markVisibleSeen() {
        for project in shownStores {
            if let tab = project.activeTab, isVisible(tab, in: project) { project.markSeen(tab) }
        }
    }

    /// The store each window shows in front: its project's own, or the store of the server's place its tab shows.
    var shownStores: [ProjectStore] {
        windows.compactMap { $0.selectedProject?.shownStore }
    }
}
