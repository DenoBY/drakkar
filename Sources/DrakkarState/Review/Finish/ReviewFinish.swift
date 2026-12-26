import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// What the merges, pushes and deletes of a review need from it.
@MainActor
protocol ReviewFinishDelegate: AnyObject, ReviewFlow {
    /// The branch workspaces merge into: the main checkout's.
    var mainBranch: String { get }
    /// The services of the place's machine, serving its project.
    var services: ReviewServices? { get }
    /// Notes on the lines of the copies: a merge counts those not sent.
    var notebook: ReviewNotebook { get }
    /// True when Review offers Merge for the copy.
    func canMerge(_ workspace: WorkspaceModel) -> Bool
    /// True when Review offers Push for the copy.
    func canPush(_ workspace: WorkspaceModel) -> Bool
    /// Where Merge of `workspace` goes.
    func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget
    /// Reads the status of a copy and, for a workspace, its commits not in `base`.
    func copyFacts(of workspace: WorkspaceModel, base: String) async throws -> CopyFacts
    /// True when an agent other than `caller` works or waits in `workspace`.
    func hasWorkingAgent(in workspace: WorkspaceModel, besides caller: String?) -> Bool
    /// The Review dialog open about `workspace`; `nil` when none is.
    func openDialogName(of workspace: WorkspaceModel) -> String?
    /// Forgets what the review keeps for each folder `result` removed.
    func forgetRemoved(_ result: RemovalResult)
    /// True for a workspace of several repositories, which merges and pushes with all its projects.
    func isGroup(_ workspace: WorkspaceModel) -> Bool
    /// Merge, Push and Delete of workspaces of several repositories, which some of these hand over to.
    var groupFinish: ReviewGroupFinish { get }
}

@MainActor
protocol ReviewFinishProject: AnyObject {
    var project: Project { get }
    func agent(of workspace: WorkspaceModel) -> AgentKind
    var services: StoreServices { get }
    var copies: [WorkspaceModel] { get }
    var tabs: [TabModel] { get }
    func tabs(for workspace: WorkspaceModel) -> [TabModel]
    func toolName(of workspace: WorkspaceModel) -> String
    var notice: ProjectNotice? { get set }
    var agentFilesCarry: AgentFilesCarryNotice? { get }
    func takeAgentFilesCarry()
    func holdingNotices<Result>(_ body: () async -> Result) async -> Result
    func refreshGit() async
    func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget
    func mergeParent(of workspace: WorkspaceModel) -> WorkspaceModel?
    func mergePlaceNames() -> [String: String]
    func noteMergedInBacklog(_ workspace: WorkspaceModel, commit: String?, wholeGroup: Bool)
    func noteWorkspaceDeleted(at path: String, batch: UUID?, wasMerged: Bool)
    func checkBranchName(_ name: String, renaming current: String?, in places: [BranchNamePlace]) async -> PushNameCheck
    func renameRefusal(of workspace: WorkspaceModel) -> BranchRenameRefusal?
    func groupMembers(of workspace: WorkspaceModel) -> [GroupMember]
    func removalContext(base: String) -> RemovalContext
    var unsavedDocuments: (any ReviewUnsavedDocuments)? { get }
    var finishRemovals: any ReviewFinishRemovals { get }
    var finishAgentFiles: any ReviewFinishAgentFiles { get }
    var finishTabs: any ReviewFinishTabs { get }
    var finishBranches: any ReviewFinishBranches { get }
    var localBranches: any ReviewLocalBranches { get }
    var syncedLines: any ReviewSyncedLines { get }
    var groupRecords: any ReviewGroupRecords { get }
    var worktreeLayout: WorktreeLayout? { get }
    func retireTabs(at keys: Set<String>, batch: UUID, by deletes: HostDeletes)
    func flushPreferences(through flush: any ReviewPreferencesFlush) async
}

extension ProjectStore: ReviewFinishProject {
    var unsavedDocuments: (any ReviewUnsavedDocuments)? { files }
    var finishRemovals: any ReviewFinishRemovals { removals }
    var finishAgentFiles: any ReviewFinishAgentFiles { agentCopies }
    var finishTabs: any ReviewFinishTabs { tabState }
    var finishBranches: any ReviewFinishBranches { worktrees }
    var localBranches: any ReviewLocalBranches { gitState }
    var syncedLines: any ReviewSyncedLines { settings }
    var groupRecords: any ReviewGroupRecords { groups }
    var worktreeLayout: WorktreeLayout? { watch.worktreeLayout }

    func retireTabs(at keys: Set<String>, batch: UUID, by deletes: HostDeletes) {
        deletes.retire(keys, batch: batch, in: self)
    }

    func flushPreferences(through flush: any ReviewPreferencesFlush) async {
        await flush.flushPreferences(of: self)
    }
}

@MainActor
protocol ReviewUnsavedDocuments: AnyObject {
    var tabs: [EditorDocument] { get }
    var unsavedTabs: [EditorDocument] { get }
    func saveOverDisk(_ documents: [EditorDocument]) async
}

extension FilesStore: ReviewUnsavedDocuments {}

@MainActor
protocol ReviewFinishRemovals: ReviewFinishClaims {
    var removingWorktrees: Set<String> { get set }
    func noteRemoval(_ result: RemovalResult)
}

extension WorkspaceRemovals: ReviewFinishRemovals {}

@MainActor
protocol ReviewCarryShown: AnyObject {
    func showCarry(_ carry: AgentFilesCarry, of folder: URL, name: String, base: URL, byUser: Bool)
}

@MainActor
protocol ReviewFinishAgentFiles: ReviewCarryShown {
    func agentFilesBaseName(of copy: WorkspaceModel) -> String?
    @discardableResult
    func syncAgentFiles(of copy: WorkspaceModel) async -> [AgentFileConflict]
    var agentFileCheckTask: Task<Void, Never>? { get }
}

extension AgentCopies: ReviewFinishAgentFiles {}

@MainActor
protocol ReviewWorkspaceTabs: AnyObject {
    func tab(for workspace: WorkspaceModel) -> TabModel?
}

@MainActor
protocol ReviewFinishTabs: ReviewWorkspaceTabs {
    func unsavedFiles(at keys: Set<String>, nested: Bool) -> [UnsavedFile]
    func runningPrograms(in tab: TabModel, foregrounds: [UUID: PaneForeground]) -> TabPrograms?
}

extension ProjectTabs: ReviewFinishTabs {}

@MainActor
protocol ReviewFinishBranches: AnyObject {
    func renameBranch(of copy: WorkspaceModel, from current: String, to branch: String) async throws
}

extension ProjectWorktrees: ReviewFinishBranches {}

@MainActor
protocol ReviewLocalBranches: AnyObject {
    func readLocalBranches() async
}

extension ProjectGitState: ReviewLocalBranches {}

@MainActor
protocol ReviewSyncedLines: AnyObject {
    func snapshot() -> WorkspaceSettingsSnapshot
}

extension WorkspaceSettingsState: ReviewSyncedLines {}

@MainActor
protocol ReviewGroupRecords: AnyObject {
    func workspaceGroup(of workspace: WorkspaceModel) -> WorkspaceGroup?
}

extension WorkspaceGroups: ReviewGroupRecords {}

@MainActor
protocol ReviewFinishApp: AnyObject {
    var deletes: HostDeletes { get }
    var trash: TrashKeeper { get }
    var settings: Settings { get }
    var commandKeys: CommandKeys { get }
    var services: StoreServices { get }
    var agentTokens: Set<String> { get }
    var preferencesFlush: any ReviewPreferencesFlush { get }
    var toldDialogs: any ReviewToldDialogs { get }
    func stopSetup(at path: URL) async
    func undoDelete(_ batch: UUID) async -> [RestoreFailure]?
}

extension AppStore: ReviewFinishApp {
    var commandKeys: CommandKeys { appSettings.commandKeys }
    var preferencesFlush: any ReviewPreferencesFlush { preferences }
    var toldDialogs: any ReviewToldDialogs { agentRuns.agentPlacements }

    func stopSetup(at path: URL) async {
        for store in allStores {
            await store.setups.stopSetup(at: path)
        }
    }
}

@MainActor
protocol ReviewToldDialogs: AnyObject {
    func sent() async
}

extension AgentPlacements: ReviewToldDialogs {}

@MainActor
protocol ReviewPreferencesFlush: AnyObject {
    func flushPreferences(of store: ProjectStore) async
}

extension Preferences: ReviewPreferencesFlush {}

/// The ways a workspace of one repository ends from Review: Merge, Push and Delete, by the user or by an agent's
/// tool, run on this Mac's host, and what the window keeps of the Deletes the host runs.
@MainActor
@Observable
package final class ReviewFinish {
    static let log = DrakkarLog(.git)

    /// Workspaces their own agent deleted with `delete_workspace`, or merged with `delete`, which this Mac's host
    /// deletes once that agent's turn ends, by the id of the agent's pane: what the window knew at the ask.
    @ObservationIgnored var deferredInHost: [String: DeferredInHost] = [:]
    /// The Deletes an agent asked for that this Mac's host runs now, by the id the host's ask before their folders go
    /// carries.
    @ObservationIgnored var deletingInHost: [UUID: DeletingInHost] = [:]
    /// The ids of every Delete this review asked this Mac's host to run now, over or not: an ask or an end with another
    /// id is another client's Delete.
    @ObservationIgnored var askedInHost: Set<UUID> = []
    /// The merge this Mac's host runs for the Merge dialog shown as `dialog`, by the id its stop names: closing that
    /// dialog stops it up to right before git.
    @ObservationIgnored var mergingInHost: (dialog: Int, id: UUID)?
    /// The Deletes asked of this Mac's host whose answer was lost, by their id: the end the host tells shows how they
    /// went.
    @ObservationIgnored var unknownInHost: [UUID: DeletingInHost] = [:]
    /// The folders whose tabs the window retired for another client's Delete, under its trash batch: they get their
    /// agents back if the workspace stays.
    @ObservationIgnored var retiredForOthers: [OthersDelete: (batch: UUID, folders: [URL])] = [:]
    @ObservationIgnored private(set) weak var project: (any ReviewFinishProject)?
    @ObservationIgnored private(set) weak var center: ReviewCenter?
    @ObservationIgnored private(set) weak var app: (any ReviewFinishApp)?
    /// The review whose workspaces these are.
    @ObservationIgnored weak var delegate: (any ReviewFinishDelegate)?

    init(project: any ReviewFinishProject, center: ReviewCenter) {
        self.project = project
        self.center = center
        app = center.app
    }

    /// Stops the merge the dialog shown as `generation` asked this Mac's host for, which goes on only up to right
    /// before git: the dialog no longer waits for it.
    func stopMerge(ofDialog generation: Int) {
        guard let merging = mergingInHost, merging.dialog == generation, let app else { return }
        mergingInHost = nil
        let deletes = app.deletes.hostDeletes(on: project?.services)
        Task { await deletes.stopMerge(merging.id) }
    }
}

extension ReviewFinish: ReviewFlowPart {
    var flow: (any ReviewFlow)? { delegate }

    var mainBranch: String { delegate?.mainBranch ?? "HEAD" }
    var services: ReviewServices? { delegate?.services }

    func canMerge(_ workspace: WorkspaceModel) -> Bool { delegate?.canMerge(workspace) ?? false }
    func canPush(_ workspace: WorkspaceModel) -> Bool { delegate?.canPush(workspace) ?? false }

    func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget {
        delegate?.mergeTarget(of: workspace) ?? MergeTarget(branch: mainBranch, folder: workspace.path, isParent: false)
    }

    func copyFacts(of workspace: WorkspaceModel, base: String) async throws -> CopyFacts {
        guard let delegate else { throw CancellationError() }
        return try await delegate.copyFacts(of: workspace, base: base)
    }

    func hasWorkingAgent(in workspace: WorkspaceModel, besides caller: String?) -> Bool {
        delegate?.hasWorkingAgent(in: workspace, besides: caller) ?? false
    }

    func openDialogName(of workspace: WorkspaceModel) -> String? { delegate?.openDialogName(of: workspace) }
}
