import DrakkarModel
import Foundation
import Observation

/// What the model of a project tells its project.
@MainActor
protocol ProjectModelDelegate: AnyObject {
    /// Follows the tab now in front.
    func activeTabChanged()
}

extension ProjectStore: ProjectModelDelegate {
    func activeTabChanged() {
        // The Files tree follows the copy of the tab in front, and a file tab shows its file.
        files?.followActiveTab()
        review?.followShownCopy()
    }
}

/// What every part of an open project reads: its working copies, its tabs and the services it reaches its
/// machine through.
@MainActor
@Observable
package final class ProjectModel {
    package let project: Project
    /// The project's own checkout: YOUR BRANCH, or YOUR FOLDER without git.
    package let main: WorkspaceModel
    package internal(set) var repository: RepositoryState = .unknown
    /// Workspaces of the project, in the workspace root and the old in-repository folder, in creation
    /// order; a missing one stays while it has tabs.
    package internal(set) var workspaces: [WorkspaceModel] = []
    /// Child workspaces by the path of their parent, one of ``workspaces``; ``workspaces`` holds them too.
    ///
    /// A child whose parent is not listed is not here: it is a top-level workspace.
    package internal(set) var childWorkspaces: [URL: [WorkspaceModel]] = [:]
    /// Agents' copies by the path of the copy they are shown under: ``main`` or one of ``workspaces``.
    package internal(set) var agentWorktrees: [URL: [WorkspaceModel]] = [:]
    /// Worktrees of the repository that are neither the project's nor its agents', for the EXTERNAL group.
    package internal(set) var externalWorktrees: [WorkspaceModel] = []
    /// Every tab, open or running in the background, in creation order as the user reordered it
    /// (``ProjectTabs/moveTab(_:to:)``).
    package internal(set) var tabs: [TabModel] = []
    package internal(set) var activeTabID: UUID? {
        didSet { if activeTabID != oldValue { delegate?.activeTabChanged() } }
    }
    /// Over the client its server is reached through now, for a server's place (``ProjectStore/take(_:)``).
    @ObservationIgnored private(set) var services: StoreServices
    /// True once the project closed: it checks no more copies.
    @ObservationIgnored var isClosed = false
    @ObservationIgnored weak var delegate: (any ProjectModelDelegate)?

    init(project: Project, services: StoreServices) {
        self.project = project
        self.services = Self.services(services, serving: project)
        main = WorkspaceModel(path: project.root, isMain: true, branch: nil, folderName: project.name)
    }

    /// Goes on over `services`, made over another client of the project's server.
    func take(_ services: StoreServices) {
        self.services = Self.services(services, serving: project)
    }

    /// The same services with the watches of `project`: a host watches only for a project.
    private static func services(_ services: StoreServices, serving project: Project) -> StoreServices {
        var services = services
        services.folderWatcher = services.folderWatcher.serving(project: project.root)
        return services
    }

    /// Tabs in strip order: the main checkout's terminal tabs, then each workspace's in sidebar
    /// order, then custom tabs in the order they opened.
    package var orderedTabs: [TabModel] {
        let workspaceTabs = workspaces.flatMap { workspace in
            tabs.filter { $0.workspacePath == workspace.path && $0.content == .panes }
        }
        let known = Set(mainTabs.map(\.id) + workspaceTabs.map(\.id))
        return mainTabs + workspaceTabs + tabs.filter { !known.contains($0.id) }
    }

    /// Tabs shown in the strip.
    package var openTabs: [TabModel] {
        orderedTabs.filter(\.isOpen)
    }

    /// The tab shown in the work area.
    package var activeTab: TabModel? {
        activeTabID.flatMap(tab(id:))
    }

    /// Terminal tabs of the main checkout, open or in the background.
    ///
    /// Tabs another part of the app draws are not counted or listed under
    /// YOUR BRANCH.
    package var mainTabs: [TabModel] {
        tabs.filter { $0.workspacePath == main.path && $0.content == .panes }
    }

    /// The tab with `id`, open or in the background.
    package func tab(id: UUID) -> TabModel? {
        tabs.first { $0.id == id }
    }

    /// The tab a pane belongs to, open or in the background.
    package func tab(of pane: PaneModel) -> TabModel? {
        tabs.first { $0.panes[pane.id] === pane }
    }

    func openPane(in session: AgentSession) -> (tab: TabModel, pane: PaneModel)? {
        let open = tabs.flatMap { tab in tab.orderedPanes.map { (tab: tab, pane: $0) } }.filter {
            $0.pane.kind == session.agent && $0.pane.sessionID == session.id && $0.pane.launch.waiting == nil
        }
        return open.first { $0.pane.isUp } ?? open.first
    }

    /// True for the model of a place on a server.
    var isServerPlace: Bool {
        services.server != nil
    }

    /// The terminal tabs of a copy in strip order, open or in the background.
    package func tabs(for workspace: WorkspaceModel) -> [TabModel] {
        tabs.filter { $0.workspacePath == workspace.path && $0.content == .panes }
    }

    /// Every working copy but the main checkout: workspaces, agents' copies, external worktrees.
    var copies: [WorkspaceModel] {
        workspaces + agentWorktrees.values.flatMap(\.self) + externalWorktrees
    }

    /// The child workspaces of `workspace`, in list order; empty for the main checkout and a copy without any.
    package func children(of workspace: WorkspaceModel) -> [WorkspaceModel] {
        childWorkspaces[workspace.path] ?? []
    }

    /// The workspaces shown at the top of the list: every one whose parent is not listed.
    package var topLevelWorkspaces: [WorkspaceModel] {
        workspaces.filter { $0.parentPath == nil }
    }

    /// Every workspace in tree order, each child right under its parent, with its depth: 0 for a
    /// top-level one, 1 for its child.
    package var workspaceTree: [(workspace: WorkspaceModel, depth: Int)] {
        var tree: [(workspace: WorkspaceModel, depth: Int)] = []
        var seen = Set<ObjectIdentifier>()
        func add(_ workspace: WorkspaceModel, depth: Int) {
            guard seen.insert(ObjectIdentifier(workspace)).inserted else { return }
            tree.append((workspace, depth))
            children(of: workspace).forEach { add($0, depth: depth + 1) }
        }
        topLevelWorkspaces.forEach { add($0, depth: 0) }
        return tree
    }

    /// The listed copy `copy` is compared with and merged into: an agent's copy's parent, or a child
    /// workspace's parent workspace while its folder is there; `nil` for any other copy.
    ///
    /// The one answer to "who is my parent": Review's base, the counts and ``ProjectStore/mergeTarget(of:)`` ask it.
    package func parentWorkspace(of copy: WorkspaceModel) -> WorkspaceModel? {
        guard let parentPath = copy.parentPath else { return nil }
        let key = PathKey.normalized(parentPath)
        let parent = ([main] + workspaces).first { PathKey.normalized($0.path) == key }
        // A missing parent keeps its row while it has tabs, but there is nothing to merge into.
        if copy.isWorkspace, parent?.availability != .present { return nil }
        return parent
    }

    /// The workspaces whose folders are there, before a read of the list.
    var presentWorkspaces: Set<ObjectIdentifier> {
        Set(workspaces.filter { $0.availability == .present }.map(ObjectIdentifier.init))
    }

    /// The present agents' copies and external worktrees.
    var watchedCopies: [WorkspaceModel] {
        (agentWorktrees.values.flatMap(\.self) + externalWorktrees).filter { $0.availability == .present }
    }

    /// The agents' copies shown under `workspace`, in the order git lists them.
    package func agentWorktrees(of workspace: WorkspaceModel) -> [WorkspaceModel] {
        agentWorktrees[workspace.path] ?? []
    }

    /// The most important status of the whole project, for its tab in the title bar.
    package var status: AgentStatus {
        AgentStatus.rollup(tabs.map(\.status))
    }

    /// The most important status of the main checkout's tabs.
    package var mainStatus: AgentStatus {
        AgentStatus.rollup(mainTabs.map(\.status))
    }

    /// The status of a workspace row: the most important of its tabs.
    package func status(of workspace: WorkspaceModel) -> AgentStatus {
        AgentStatus.rollup(tabs(for: workspace).map(\.status))
    }
}
