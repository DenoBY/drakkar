import DrakkarCore
import DrakkarModel
import Foundation

/// What the window of a project, its views and its Review, Files and Git read from the app through the project.
@MainActor
package protocol ProjectWindowApp: ProjectScreensApp {
    /// The corner of the status bar.
    var activitiesApp: any ProjectActivitiesApp { get }
    /// The sizes of the panels, the same in every project window.
    var panelsApp: any ProjectPanelsApp { get }
    /// The deleted workspaces whose teardown failed.
    var teardownsApp: any ProjectTeardownsApp { get }
}

extension AppStore: ProjectWindowApp {
    package var activitiesApp: any ProjectActivitiesApp { setupActivities }
    package var panelsApp: any ProjectPanelsApp { panels }
    package var teardownsApp: any ProjectTeardownsApp { workspaceTrash }
}

extension ProjectWindowApp {
    /// See ``ProjectPanelsApp/gitTreeWidth``.
    package var gitTreeWidth: Double? { panelsApp.gitTreeWidth }
    /// See ``ProjectPanelsApp/gitTreeHidden``.
    package var gitTreeHidden: Bool { panelsApp.gitTreeHidden }
    /// See ``ProjectPanelsApp/gitDetailsWidth``.
    package var gitDetailsWidth: Double? { panelsApp.gitDetailsWidth }
    /// See ``ProjectPanelsApp/gitCommitFilesShare``.
    package var gitCommitFilesShare: Double? { panelsApp.gitCommitFilesShare }

    /// See ``ProjectPanelsApp/resizeGitTree(to:)``.
    package func resizeGitTree(to width: Double?) { panelsApp.resizeGitTree(to: width) }

    /// See ``ProjectPanelsApp/hideGitTree(_:)``.
    package func hideGitTree(_ hidden: Bool) { panelsApp.hideGitTree(hidden) }

    /// See ``ProjectPanelsApp/resizeGitDetails(to:)``.
    package func resizeGitDetails(to width: Double?) { panelsApp.resizeGitDetails(to: width) }

    /// See ``ProjectPanelsApp/resizeGitCommitFiles(to:)``.
    package func resizeGitCommitFiles(to share: Double?) { panelsApp.resizeGitCommitFiles(to: share) }

    /// See ``ProjectTeardownsApp/trashEntryWork``.
    package var trashEntryWork: [URL: TrashEntryWork] { teardownsApp.trashEntryWork }

    /// See ``ProjectTeardownsApp/failedTeardowns(of:)``.
    package func failedTeardowns(of root: URL) -> [TrashedWorktree] { teardownsApp.failedTeardowns(of: root) }

    /// See ``ProjectTeardownsApp/failedTeardowns()``.
    @discardableResult
    package func failedTeardowns() async -> [TrashedWorktree] { await teardownsApp.failedTeardowns() }

    /// See ``ProjectTeardownsApp/isRunningTeardown(_:)``.
    package func isRunningTeardown(_ entry: TrashedWorktree) -> Bool { teardownsApp.isRunningTeardown(entry) }

    /// See ``ProjectTeardownsApp/runTeardownAgain(_:)``.
    @discardableResult
    package func runTeardownAgain(_ entry: TrashedWorktree) async -> PurgeResult? {
        await teardownsApp.runTeardownAgain(entry)
    }

    /// See ``ProjectTeardownsApp/eraseWithoutTeardown(_:)``.
    @discardableResult
    package func eraseWithoutTeardown(_ entry: TrashedWorktree) async -> PurgeResult? {
        await teardownsApp.eraseWithoutTeardown(entry)
    }
}

/// The settings the project's window follows, the app's screens it opens and the shared lines it shows.
@MainActor
package protocol ProjectScreensApp: AnyObject {
    var settings: Settings { get }
    var scratch: ScratchStore { get }
    var inbox: InboxStore { get }
    var sharedFiles: SharedFilesRunner { get }
    func window(of project: ProjectStore) -> WindowModel?
    func select(_ project: ProjectStore, keepsInbox: Bool)
    func useAgent(_ kind: AgentKind, at path: String) async
}

extension AppStore: ProjectScreensApp {}

/// The corner of the status bar, where the background work of a project and of its Review, Files and Git shows.
@MainActor
package protocol ProjectActivitiesApp: AnyObject {
    var activities: ActivityCenter { get }
    func activityMachine(of store: ProjectStore) -> ActivityMachine
}

/// The sizes of the panels of the project windows, the same in every project.
@MainActor
package protocol ProjectPanelsApp: AnyObject {
    var sidebarWidth: Double? { get }
    func resizeSidebar(to width: Double?)
    var filesPanelWidth: Double? { get }
    func resizeFilesPanel(to width: Double?)
    var askPanelWidth: Double? { get }
    func resizeAskPanel(to width: Double?)
    var gitLogHeight: Double? { get }
    func resizeGitLog(to height: Double?)
    var gitTreeWidth: Double? { get }
    func resizeGitTree(to width: Double?)
    var gitTreeHidden: Bool { get }
    func hideGitTree(_ hidden: Bool)
    var gitDetailsWidth: Double? { get }
    func resizeGitDetails(to width: Double?)
    var gitCommitFilesShare: Double? { get }
    func resizeGitCommitFiles(to share: Double?)
    var pushCommitsWidth: Double? { get }
    func resizePushCommits(to width: Double?)
    var sessionPromptsWidth: Double? { get }
    func resizeSessionPrompts(to width: Double?)
}

/// The deleted workspaces whose teardown failed at the purge, which the project's workspace settings list.
@MainActor
package protocol ProjectTeardownsApp: AnyObject {
    func failedTeardowns(of root: URL) -> [TrashedWorktree]
    @discardableResult
    func failedTeardowns() async -> [TrashedWorktree]
    func isRunningTeardown(_ entry: TrashedWorktree) -> Bool
    var trashEntryWork: [URL: TrashEntryWork] { get }
    @discardableResult
    func runTeardownAgain(_ entry: TrashedWorktree) async -> PurgeResult?
    @discardableResult
    func eraseWithoutTeardown(_ entry: TrashedWorktree) async -> PurgeResult?
}
