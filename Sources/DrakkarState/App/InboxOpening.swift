import DrakkarModel
import Foundation

@MainActor
package protocol InboxOpeningApp: AnyObject {
    var inboxScreen: any InboxScreen { get }
    var projectWindows: [WindowModel] { get }
    var areWindowsRestored: Bool { get }
    func selectForInbox(_ project: ProjectStore)
    func projectToOpenForInbox() async -> URL?
    func openProjectForInbox(_ root: URL) async
}

extension AppStore: InboxOpeningApp {
    package var inboxScreen: any InboxScreen { inbox }
    package var projectWindows: [WindowModel] { appWindows.windows }
    package var areWindowsRestored: Bool { stateKeeper.isReady }
    package func selectForInbox(_ project: ProjectStore) { appWindows.select(project) }
    package func openProjectForInbox(_ root: URL) async { await open(root) }
}

@MainActor
package protocol InboxScreen: AnyObject {
    var isScreenOpen: Bool { get }
    var itemToShow: UUID? { get }
    func screenOpened()
    func screenClosed()
    func showHandled()
}

extension InboxStore: InboxScreen {}

@MainActor
package final class InboxOpening {
    private let app: any InboxOpeningApp
    /// True while a project opens for what the Inbox wants shown.
    private var isOpeningProject = false

    package init(app: any InboxOpeningApp) {
        self.app = app
    }

    /// Opens what the Inbox wants shown and tells it whether a window shows it; runs again as what it read changes.
    ///
    /// - Parameter front: Finds the project of the window nearest the front.
    package func follow(front: () -> ProjectStore?) {
        let inbox = app.inboxScreen
        // Opened first: a change made inside this pass does not start another, and what the screen
        // selects counts as read only once it is told it opened.
        openWanted(front: front)
        let isShown = app.projectWindows.contains { $0.selectedProject?.viewState.isInboxOpen == true }
        if isShown != inbox.isScreenOpen {
            if isShown { inbox.screenOpened() } else { inbox.screenClosed() }
        }
    }

    private func openWanted(front: () -> ProjectStore?) {
        let inbox = app.inboxScreen
        guard inbox.itemToShow != nil else { return }
        // A window's controller outlives it for a moment: the project it shows may be closed already.
        let shown = front().flatMap { project in
            app.projectWindows.contains { $0.selectedProject === project } ? project : nil
        }
        if let project = shown ?? app.projectWindows.first?.selectedProject {
            app.selectForInbox(project)
            project.viewState.openInbox()
            inbox.showHandled()
        } else if app.areWindowsRestored, !isOpeningProject {
            isOpeningProject = true
            Task { [weak self] in
                // With no project known, Welcome stays and the request waits for a project.
                guard let root = await self?.app.projectToOpenForInbox() else {
                    self?.isOpeningProject = false
                    return
                }
                // Re-check after await: a project may have opened for it, or the request been handled.
                if let self, self.app.inboxScreen.itemToShow != nil,
                    self.app.projectWindows.first?.selectedProject == nil
                {
                    await self.app.openProjectForInbox(root)
                }
                self?.isOpeningProject = false
            }
        }
    }
}
