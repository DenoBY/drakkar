import DrakkarModel
import DrakkarProtocol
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
    /// Opens the Merge dialog of a workspace of several repositories.
    func beginGroupMerge(_ workspace: WorkspaceModel) async
    /// Pushes the branch of a workspace of several repositories in its projects with commits.
    @discardableResult
    func pushGroup(_ workspace: WorkspaceModel, only prefixes: [String]?, renamingTo name: String?) async -> Bool
    /// Shows what the host removed of a subagent's copy of a workspace of several repositories.
    func showCopy(_ removal: GroupRemoval, of row: WorkspaceModel, folder: URL, retired: [URL]?) async
    /// Shows what the host removed of a workspace of several repositories.
    func show(_ removal: GroupRemoval, of workspace: WorkspaceModel, group: WorkspaceGroup, retired: [URL]?) async
}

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
    @ObservationIgnored private(set) weak var project: ProjectStore?
    @ObservationIgnored private(set) weak var center: ReviewCenter?
    @ObservationIgnored private(set) weak var app: AppStore?
    /// The review whose workspaces these are.
    @ObservationIgnored weak var delegate: (any ReviewFinishDelegate)?

    init(project: ProjectStore, center: ReviewCenter) {
        self.project = project
        self.center = center
        app = center.app
    }

    /// Stops the merge the dialog shown as `generation` asked this Mac's host for, which goes on only up to right
    /// before git: the dialog no longer waits for it.
    func stopMerge(ofDialog generation: Int) {
        guard let merging = mergingInHost, merging.dialog == generation, let app else { return }
        mergingInHost = nil
        let deletes = app.hostDeletes(of: project)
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
