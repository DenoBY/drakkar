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
    var screenAwake: ScreenAwake { get }
    /// The limits of each agent's account that told some, the main agent's first.
    var accountLimits: [AgentLimits] { get }
}

package struct AgentLimits {
    package let agent: AgentKind
    package let usage: AgentUsage
}

extension AppStore: ProjectWindowApp {
    package var activitiesApp: any ProjectActivitiesApp { setupActivities }
    package var panelsApp: any ProjectPanelsApp { panels }
    package var teardownsApp: any ProjectTeardownsApp { workspaceTrash }
    package var accountLimits: [AgentLimits] {
        AgentKind.offered.leading(with: settings.mainAgent).compactMap { agent in
            agentRuns.limits[agent].map { AgentLimits(agent: agent, usage: $0) }
        }
    }
}

/// The settings the project's window follows, the app's screens it opens and the shared lines it shows.
@MainActor
package protocol ProjectScreensApp: AnyObject {
    var settings: Settings { get }
    var scratch: ScratchStore { get }
    var inbox: InboxStore { get }
    var sharedFiles: SharedFilesRunner { get }
    /// The windows of the projects.
    var windowsApp: any ProjectWindowsApp { get }
    var agentPrograms: AgentPrograms { get }
    func useAgent(_ kind: AgentKind, at path: String) async
    func retryUnready(_ kind: AgentKind) async
}

extension AppStore: ProjectScreensApp {
    package var windowsApp: any ProjectWindowsApp { appWindows }
}

/// The open projects and the windows that show them.
@MainActor
package protocol ProjectWindowsApp: AnyObject {
    var projects: [ProjectStore] { get }
    func project(at root: URL) -> ProjectStore?
    func isOpen(_ store: ProjectStore) -> Bool
    func window(of project: ProjectStore) -> WindowModel?
    func window(of view: ProjectViewState) -> WindowModel?
    func select(_ project: ProjectStore, keepsInbox: Bool)
}

extension AppWindows: ProjectWindowsApp {}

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
    var changesPanelWidth: Double? { get }
    func resizeChangesPanel(to width: Double?)
    var changesPanelShare: Double? { get }
    func shareRightColumn(_ share: Double?)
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
