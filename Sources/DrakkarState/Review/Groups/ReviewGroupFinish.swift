import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the merges, pushes and deletes of workspaces of several repositories need from the review.
@MainActor
protocol ReviewGroupFinishDelegate: AnyObject, ReviewFlow {
    /// Notes on the lines of the copies: a merge counts those not sent.
    var notebook: ReviewNotebook { get }
    /// True when `workspace` is a workspace of a folder of several repositories.
    func isGroup(_ workspace: WorkspaceModel) -> Bool
    /// Drops what the review keeps for the copy at `path`.
    func forget(copyAt path: URL)
    /// Points the review at `workspace`.
    func pick(_ workspace: WorkspaceModel)
    /// The first merge or rebase stopped in a project of the workspace `workspace` of several repositories.
    func stoppedProject(of workspace: WorkspaceModel) -> (name: String, operation: GitOperation)?
}

@MainActor
protocol ReviewGroupFinishProject: AnyObject {
    var project: Project { get }
    var repository: RepositoryState { get }
    var services: StoreServices { get }
    var main: WorkspaceModel { get }
    var copies: [WorkspaceModel] { get }
    var tabs: [TabModel] { get }
    func tabs(for workspace: WorkspaceModel) -> [TabModel]
    func workspace(at path: URL) -> WorkspaceModel?
    func toolName(of workspace: WorkspaceModel) -> String
    var notice: ProjectNotice? { get set }
    func refreshGit() async
    func mergePlaceNames() -> [String: String]
    func noteMergedInBacklog(_ workspace: WorkspaceModel, commit: String?, wholeGroup: Bool)
    func noteWorkspaceDeleted(at path: String, batch: UUID?, wasMerged: Bool)
    func projects(of copy: WorkspaceModel) -> [CopyProject]
    func status(of project: CopyProject, in copy: WorkspaceModel, among projects: [CopyProject]) async throws
        -> StatusSnapshot
    func groupMembers(of workspace: WorkspaceModel) -> [GroupMember]
    func groupMembers(of workspace: WorkspaceModel, allOn branch: String) -> [GroupMember]?
    func renameGroupBranch(of workspace: WorkspaceModel, members: [GroupMember], from current: String, to name: String)
        async throws
    func removalContext(base: String) -> RemovalContext
    var memberProjects: [any ReviewGroupFinishProject] { get }
    var groupRemovals: any ReviewGroupRemovals { get }
    var groupAgentFiles: any ReviewGroupAgentFiles { get }
    var groupFinishRecords: any ReviewGroupFinishRecords { get }
    var workspaceTabs: any ReviewWorkspaceTabs { get }
    func workspacesChanged()
    func flushPreferences(through flush: any ReviewPreferencesFlush) async
}

extension ProjectStore: ReviewGroupFinishProject {
    var memberProjects: [any ReviewGroupFinishProject] { members }
    var groupRemovals: any ReviewGroupRemovals { removals }
    var groupAgentFiles: any ReviewGroupAgentFiles { agentCopies }
    var groupFinishRecords: any ReviewGroupFinishRecords { groups }
    var workspaceTabs: any ReviewWorkspaceTabs { tabState }

    func workspacesChanged() { watch.noteWorkspacesChanged() }
}

@MainActor
protocol ReviewGroupRemovals: ReviewFinishRemovals {
    func removalHold(
        of workspace: WorkspaceModel,
        folders: [URL],
        group: UUID?,
        checking checks: RemovalChecks,
        agreedUnsaved: Set<UUID>
    ) -> WorkspaceHold?
}

extension WorkspaceRemovals: ReviewGroupRemovals {}

@MainActor
protocol ReviewGroupAgentFiles: ReviewCarryShown {
    func groupCopy(of copy: WorkspaceModel) -> GroupCopy?
}

extension AgentCopies: ReviewGroupAgentFiles {}

@MainActor
protocol ReviewGroupFinishRecords: ReviewGroupRecords {
    func groupWorkspace(withMemberAt path: URL) -> WorkspaceModel?
    func syncGroupModels(listed: ProjectWatch?) async
}

extension WorkspaceGroups: ReviewGroupFinishRecords {}

@MainActor
protocol ReviewGroupFinishApp: RemovalContextApp {
    var deletes: HostDeletes { get }
    var trash: TrashKeeper { get }
    var preferencesFlush: any ReviewPreferencesFlush { get }
    var toldDialogs: any ReviewToldDialogs { get }
    var groupCopies: any ReviewGroupCopies { get }
}

extension AppStore: ReviewGroupFinishApp {
    var groupCopies: any ReviewGroupCopies { workspaceGroups }
}

@MainActor
protocol ReviewGroupCopies: AnyObject {
    var removingGroupCopies: Set<String> { get set }
    func reload() async
    func sendRecordsToHost() async
}

extension AppWorkspaceGroups: ReviewGroupCopies {
    func sendRecordsToHost() async { await records.flush() }
}

/// The ways a workspace of a folder of several repositories ends from Review: Merge, Push and Delete of all its
/// projects, by the user or by an agent's tool, run on this Mac's host project by project.
@MainActor
@Observable
package final class ReviewGroupFinish {
    /// What the last Merge of each workspace of several repositories put in, by ``ReviewStore/key(_:)``: `api → main,
    /// web → main`; the footer says it while no project has commits again.
    var mergedGroups: [String: String] = [:]
    /// The conflict that stopped the last Merge of each workspace of several repositories, by
    /// ``ReviewStore/key(_:)``.
    var groupConflicts: [String: ConflictFacts] = [:]
    /// The merges, pushes and deletes of workspaces of one repository, whose Deletes in this Mac's host these share.
    let finish: ReviewFinish
    @ObservationIgnored private(set) weak var project: (any ReviewGroupFinishProject)?
    @ObservationIgnored private(set) weak var center: ReviewCenter?
    @ObservationIgnored private(set) weak var app: (any ReviewGroupFinishApp)?
    /// The review whose workspaces these are.
    @ObservationIgnored weak var delegate: (any ReviewGroupFinishDelegate)?

    init(project: any ReviewGroupFinishProject, center: ReviewCenter, finish: ReviewFinish) {
        self.project = project
        self.center = center
        self.finish = finish
        app = center.app
    }
}

extension ReviewGroupFinish: ReviewFlowPart {
    var flow: (any ReviewFlow)? { delegate }

    func isGroup(_ workspace: WorkspaceModel) -> Bool { delegate?.isGroup(workspace) ?? false }
}
