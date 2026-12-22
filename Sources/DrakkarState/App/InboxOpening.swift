import DrakkarModel
import Foundation

@MainActor
package protocol InboxOpeningApp: AnyObject {
    var inboxScreen: any InboxScreen { get }
    var windowProjects: [(any InboxShowingProject)?] { get }
    var areWindowsRestored: Bool { get }
    func projectToOpenForInbox() async -> URL?
    func openProjectForInbox(_ root: URL) async
}

extension AppStore: InboxOpeningApp {
    package var inboxScreen: any InboxScreen { inbox }
    package var windowProjects: [(any InboxShowingProject)?] { appWindows.windows.map(\.selectedProject) }
    package var areWindowsRestored: Bool { stateKeeper.isReady }
    package func openProjectForInbox(_ root: URL) async { await open(root) }
}

@MainActor
package protocol InboxShowingProject: AnyObject {
    var isInboxShown: Bool { get }
    func showInboxInWindow()
}

extension ProjectStore: InboxShowingProject {
    package var isInboxShown: Bool { viewState.isInboxOpen }

    package func showInboxInWindow() {
        selectInWindow()
        viewState.openInbox()
    }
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
    package func follow(front: () -> (any InboxShowingProject)?) {
        let inbox = app.inboxScreen
        // Opened first: a change made inside this pass does not start another, and what the screen
        // selects counts as read only once it is told it opened.
        openWanted(front: front)
        let isShown = app.windowProjects.contains { $0?.isInboxShown == true }
        if isShown != inbox.isScreenOpen {
            if isShown { inbox.screenOpened() } else { inbox.screenClosed() }
        }
    }

    private func openWanted(front: () -> (any InboxShowingProject)?) {
        let inbox = app.inboxScreen
        guard inbox.itemToShow != nil else { return }
        // A window's controller outlives it for a moment: the project it shows may be closed already.
        let shown = front().flatMap { project in
            app.windowProjects.contains { $0 === project } ? project : nil
        }
        if let project = shown ?? app.windowProjects.first ?? nil {
            project.showInboxInWindow()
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
                    (self.app.windowProjects.first ?? nil) == nil
                {
                    await self.app.openProjectForInbox(root)
                }
                self?.isOpeningProject = false
            }
        }
    }
}
