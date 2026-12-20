import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

/// What the merges and removals of a project's workspaces take from the app: the projects whose copies a check marks
/// merged, what a Delete would tell, the Inbox that a check frees, the Undo of a removal and the unsaved edits it
/// would lose.
@MainActor
protocol WorkspaceRemovalsApp: AnyObject {
    var settings: Settings { get }
    var inbox: InboxStore { get }
    /// The copies of every project store (``AppWindows/allStores``).
    var allModels: [ProjectModel] { get }
    /// What is kept about each project.
    var preferencesApp: any SavedPreferencesApp { get }
    func undoDelete(_ batch: UUID) async -> [RestoreFailure]?
    /// The edits a removal would lose.
    var deletesApp: any ProjectDeletesApp { get }
}

extension AppStore: WorkspaceRemovalsApp {
    var allModels: [ProjectModel] { appWindows.allStores.map(\.model) }
}

/// A store of a project's machine as a removal asks what keeps a folder there: the removals, creations and setups
/// under way, and the agents of its tabs.
@MainActor
protocol RemovalHolder: AnyObject {
    /// The store's copies and tabs.
    var model: ProjectModel { get }
    var removals: WorkspaceRemovals { get }
    var creations: WorkspaceCreation { get }
    var setups: WorkspaceSetups { get }
    func workspace(at path: URL) -> WorkspaceModel?
}

extension ProjectStore: RemovalHolder {}

/// Hears that a Merge or removal let go of workspaces it held (``WorkspaceRemovals/finishingByUser``).
@MainActor
protocol WorkspaceHoldsDelegate: AnyObject {
    /// The workspaces at `keys`, normalized paths, are no longer held.
    func removals(_ removals: WorkspaceRemovals, released keys: Set<String>)
}

/// What the merges and removals of a project's workspaces need from the project: its notice and Review, the host
/// that removes, the stores of its machine, where its workspaces merge, and the backlog a merge moves on.
@MainActor
protocol WorkspaceRemovalsDelegate: AnyObject {
    var notice: ProjectNotice? { get set }
    /// The project's Review, once it was made.
    var review: ReviewStore? { get }
    /// The project's Review, made now when it was not yet.
    func openReview() -> ReviewStore?
    /// The host of the project's machine as its Merges and Deletes are asked for.
    var hostDeletes: HostWorkspaceDeletes? { get }
    /// The stores of the project's machine, and those of them that have tabs.
    var machineHolders: (all: [any RemovalHolder], tabbed: [any RemovalHolder]) { get }
    func workspace(at path: URL) -> WorkspaceModel?
    func toolName(of workspace: WorkspaceModel) -> String
    func mergeParent(of workspace: WorkspaceModel) -> WorkspaceModel?
    func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget
    func groupMembers(of workspace: WorkspaceModel) -> [GroupMember]
    func noteMergedInBacklog(_ workspace: WorkspaceModel, commit: String?, wholeGroup: Bool)
    func noteMergeUndoneInBacklog(_ workspace: WorkspaceModel)
}

extension ProjectStore: WorkspaceRemovalsDelegate {
    func openReview() -> ReviewStore? {
        review ?? app?.reviews?.store(for: self)
    }

    var hostDeletes: HostWorkspaceDeletes? {
        app?.deletesApp.hostDeletes(of: self)
    }

    var machineHolders: (all: [any RemovalHolder], tabbed: [any RemovalHolder]) {
        let stores = app?.deletesApp.machineStores(of: self) ?? (all: [self], tabbed: [self])
        return (stores.all, stores.tabbed)
    }
}

/// The merges and removals of a project's workspaces under way: the workspaces the user's Merge or Delete or
/// Drakkar's removal claimed, the worktrees a removal plan takes down, the merged children this Mac's host removes,
/// and the checks that find agents' children merged.
@MainActor
@Observable
package final class WorkspaceRemovals {
    /// Workspaces being merged or removed right now, by normalized path.
    ///
    /// The user's Merge or Delete from Review claims one, and so does Drakkar's removal of a merged
    /// child once its last check passed. Whoever claims it first has it; the other leaves it alone.
    @ObservationIgnored var finishingByUser: Set<String> = [] {
        didSet {
            let released = oldValue.subtracting(finishingByUser)
            if !released.isEmpty { holds?.removals(self, released: released) }
        }
    }
    /// Hears the workspaces ``finishingByUser`` lets go.
    @ObservationIgnored weak var holds: (any WorkspaceHoldsDelegate)?
    /// Worktrees a removal plan tears down, removes or drops while it is under way, by normalized path.
    @ObservationIgnored var removingWorktrees: Set<String> = []
    /// Merged children this Mac's host is removing once the window retired their tabs, by normalized path.
    @ObservationIgnored var removingMerged: [String: RemovingMerged] = [:]
    /// Agents' child workspaces to check for a merge into their parent, by normalized path.
    @ObservationIgnored private var pendingMergeChecks: Set<String> = []
    @ObservationIgnored var mergeCheckTask: Task<Void, Never>?
    /// The project whose workspaces these are.
    @ObservationIgnored weak var delegate: (any WorkspaceRemovalsDelegate)?
    /// The project's copies, tabs and services.
    let model: ProjectModel
    /// The watch on the project's folder: the worktree layout a check tells, and the lists a removal makes old.
    let watch: ProjectWatch
    /// The workspaces of the folder of several repositories, which are checked and removed whole.
    let groups: WorkspaceGroups
    /// The merges and removals of the folder of several this project is a hidden member of; `nil` for a project
    /// with a window.
    @ObservationIgnored weak let owner: WorkspaceRemovals?
    @ObservationIgnored weak let app: (any WorkspaceRemovalsApp)?

    static let log = DrakkarLog(.workspaces)

    init(
        model: ProjectModel,
        watch: ProjectWatch,
        groups: WorkspaceGroups,
        owner: WorkspaceRemovals?,
        app: (any WorkspaceRemovalsApp)?
    ) {
        self.model = model
        self.watch = watch
        self.groups = groups
        self.owner = owner
        self.app = app
    }

    /// The services the removals reach the project's machine through.
    var services: StoreServices { model.services }

    /// True while a removal plan takes down the folder at the normalized path `key` or one it lies in.
    func removesFolder(around key: String) -> Bool {
        removingWorktrees.contains { PathKey.isWithin(key, $0) }
    }

    /// Puts the agents' children at `keys`, normalized paths, in line for the check of their merge.
    func queueMergeChecks(_ keys: [String]) {
        guard !model.isClosed, !keys.isEmpty else { return }
        pendingMergeChecks.formUnion(keys)
        guard mergeCheckTask == nil else { return }
        // Holds the store only while one child is checked; closing the project cancels it.
        mergeCheckTask = Task { [weak self] in
            while !Task.isCancelled, let key = self?.pendingMergeChecks.popFirst() {
                await self?.checkMerged(childAt: key)
            }
            guard !Task.isCancelled else { return }
            self?.mergeCheckTask = nil
            self?.mergeChecksEnded()
        }
    }

    /// Cancels the merge checks: the project stops watching.
    func stop() {
        mergeCheckTask?.cancel()
        mergeCheckTask = nil
        pendingMergeChecks = []
    }
}

/// An agent's merged child this Mac's host is removing, whose tabs the window retired at its ask.
struct RemovingMerged {
    /// Its name in the notice.
    var name: String
    /// The name of where it merged, as the window names it.
    var into: String
    /// The trash batch of the removal.
    var batch: UUID
    /// The folders whose tabs retired for it.
    var folders: [URL]
    /// The record of the workspace of several repositories, with its row; `nil` for any other workspace.
    var group: (record: WorkspaceGroup, row: WorkspaceModel)?
}
