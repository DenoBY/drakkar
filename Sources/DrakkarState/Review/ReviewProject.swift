import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// What Review's views read of the project they show.
@MainActor
package protocol ReviewedProject: AnyObject {
    var main: WorkspaceModel { get }
    var workspaces: [WorkspaceModel] { get }
    var agentWorktrees: [URL: [WorkspaceModel]] { get }
    var externalWorktrees: [WorkspaceModel] { get }
    var isServerPlace: Bool { get }
    var machineHome: URL? { get }
    func workspace(at path: URL) -> WorkspaceModel?
    func children(of workspace: WorkspaceModel) -> [WorkspaceModel]
    func agent(of workspace: WorkspaceModel) -> AgentKind
    var mainAgent: AgentKind { get }
    func tabs(for workspace: WorkspaceModel) -> [TabModel]
    func status(of workspace: WorkspaceModel) -> AgentStatus
    func note(for workspace: WorkspaceModel) -> String
}

extension ProjectStore: ReviewedProject {}

typealias ReviewProject = ReviewStoreProject & ReviewNotebookProject & ReviewConflictsProject & ReviewFinishProject
    & ReviewGroupFinishProject

@MainActor
protocol ReviewStoreProject: ReviewedProject, ReviewedRepository {
    var project: Project { get }
    var repository: RepositoryState { get }
    var services: StoreServices { get }
    var mainTabs: [TabModel] { get }
    func name(of copy: WorkspaceModel) -> String
    var mainName: String { get }
    var workspaceLayout: WorktreeLayout? { get }
    var review: ReviewStore? { get set }
    /// The copy of the tab in front, whose row the sidebar selects.
    var shownCopy: WorkspaceModel { get }
    /// The files of changes open in tabs.
    var diffsInTabs: [ReviewDiffTab] { get }
    /// The file of changes the tab in front shows.
    var diffInFront: ReviewDiffTab? { get }
    func tab(of pane: PaneModel) -> TabModel?
    func parentWorkspace(of copy: WorkspaceModel) -> WorkspaceModel?
    func projects(of copy: WorkspaceModel) -> [CopyProject]
    func status(of project: CopyProject, in copy: WorkspaceModel, among projects: [CopyProject]) async throws
        -> StatusSnapshot
    func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget
    func groupMembers(of workspace: WorkspaceModel) -> [GroupMember]
    func post(_ content: NoticeContent, category: NoticeCategory?)
    func nestedWorktrees(in copy: URL) -> [String]
    /// Hands `text` of Drakkar's to the agent in `pane` as a message of its own; false when it did not take it.
    func tell(_ text: String, to pane: PaneModel, through center: ReviewCenter?) async -> Bool
    var reviewAgentFiles: any ReviewSyncedFiles { get }
    var reviewTabs: any ReviewTabs { get }
    var windowMode: any ReviewWindowMode { get }
    var defaultBases: any ReviewDefaultBases { get }
    var placeLink: any ReviewPlaceLink { get }
    var groupRecords: any ReviewGroupRecords { get }
    func reviewedRepository(of place: CopyProject) -> (any ReviewedRepository)?
    func memberReview(listing worktree: WorkspaceModel, in center: ReviewCenter?) -> ReviewStore?
    func groupHolding(_ workspace: WorkspaceModel, in center: ReviewCenter?)
        -> (review: ReviewStore, group: WorkspaceModel)?
}

extension ProjectStore: ReviewStoreProject {
    var reviewAgentFiles: any ReviewSyncedFiles { agentCopies }
    var reviewTabs: any ReviewTabs { tabState }
    var windowMode: any ReviewWindowMode { viewState }
    var defaultBases: any ReviewDefaultBases { worktrees }
    var placeLink: any ReviewPlaceLink { places }
    package var shownCopy: WorkspaceModel { tabState.shownCopy }
    var diffsInTabs: [ReviewDiffTab] { tabs.compactMap(\.reviewDiff) }
    var diffInFront: ReviewDiffTab? { activeTab?.reviewDiff }

    package func returnReviewToShownCopy() { review?.returnToShownCopy() }

    package func returnReviewToChatInFront() {
        if diffInFront == nil { returnReviewToShownCopy() }
    }

    func nestedWorktrees(in copy: URL) -> [String] { watch.nested(in: copy) }

    func tell(_ text: String, to pane: PaneModel, through center: ReviewCenter?) async -> Bool {
        await give(text, to: pane) { center?.delegate?.sendToAgent(text, in: pane, of: self) == true }
    }

    func reviewedRepository(of place: CopyProject) -> (any ReviewedRepository)? { store(of: place) }

    func memberReview(listing worktree: WorkspaceModel, in center: ReviewCenter?) -> ReviewStore? {
        guard let store = members.first(where: { $0.copies.contains { $0 === worktree } }) else { return nil }
        return center?.presentedStore(for: store)
    }

    func groupHolding(_ workspace: WorkspaceModel, in center: ReviewCenter?)
        -> (review: ReviewStore, group: WorkspaceModel)?
    {
        let root = owner ?? self
        let group =
            owner == nil
            ? (groups.workspaceGroup(of: workspace) != nil ? workspace : nil)
            : root.groups.groupWorkspace(withMemberAt: workspace.path)
        guard let group, let review = center?.store(for: root) else { return nil }
        return (review, group)
    }
}

@MainActor
protocol ReviewedRepository: AnyObject {
    var main: WorkspaceModel { get }
    var copies: [WorkspaceModel] { get }
    var busyBranches: BusyBranches { get }
    var reviewGit: any ReviewedGit { get }
    func refreshGit() async
}

extension ProjectStore: ReviewedRepository {
    var reviewGit: any ReviewedGit { gitState }
}

@MainActor
protocol ReviewedGit: AnyObject {
    var inProgress: GitOperation? { get }
    var uncommittedCount: Int { get }
    var refsRevision: Int { get }
    func branchRefs() async -> [BranchRef]
}

extension ProjectGitState: ReviewedGit {}

@MainActor
protocol ReviewSyncedFiles: AnyObject {
    func agentFilesSummary(of copy: WorkspaceModel) async -> AgentFilesReading
    func agentFilesBaseName(of copy: WorkspaceModel) -> String?
    func agentFileVersions(of path: String, in copy: WorkspaceModel) async -> AgentFileVersions?
    @discardableResult
    func carryAgentFiles(of copy: WorkspaceModel, _ direction: AgentFilesDirection, byUser: Bool) async
        -> AgentFilesCarry?
    func joinAgentFileIntoCopy(_ conflict: AgentFileConflict, in copy: WorkspaceModel) async
    func joinableAgentFiles(_ paths: [String], of copy: WorkspaceModel) async -> [String]
    func joinAgentFilesIntoCopy(_ paths: [String], of copy: WorkspaceModel) async -> [AgentFileConflict]?
    func isGroupCopy(_ copy: WorkspaceModel) -> Bool
}

extension AgentCopies: ReviewSyncedFiles {}

@MainActor
protocol ReviewTabs: AnyObject {
    func activate(_ tab: TabModel)
    func bringForward(_ workspace: WorkspaceModel)
    @discardableResult
    func showDiff(_ content: CustomTabContent, keeps: Bool, in copy: WorkspaceModel?, takesKeyboard: Bool) -> TabModel
    func title(of pane: PaneModel) -> String
}

extension ProjectTabs: ReviewTabs {}

@MainActor
protocol ReviewWindowMode: AnyObject {
    var isChangesPanelShown: Bool { get }
    func showChangesPanel()
    var reviewPosition: ReviewPosition? { get set }
}

extension ProjectViewState: ReviewWindowMode {}

@MainActor
protocol ReviewDefaultBases: AnyObject {
    func defaultBase(of copy: WorkspaceModel) -> String
}

extension ProjectWorktrees: ReviewDefaultBases {}

@MainActor
protocol ReviewPlaceLink: AnyObject {
    var isLive: Bool { get }
}

extension TabPlaces: ReviewPlaceLink {}

@MainActor
protocol ReviewFinishClaims: AnyObject {
    var finishingByUser: Set<String> { get set }
}

extension WorkspaceRemovals: ReviewFinishClaims {}

extension ProjectStore {
    var finishClaims: any ReviewFinishClaims { removals }
}

@MainActor
protocol ReviewStoreApp: AnyObject {
    var deletes: HostDeletes { get }
    func scheduleSave()
}

extension AppStore: ReviewStoreApp {}

typealias ReviewApp = ReviewStoreApp & ReviewFinishApp & ReviewGroupFinishApp
