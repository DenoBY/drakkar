import DrakkarModel
import Foundation
import Observation

/// What the Conflicts dialog of a review needs from it.
@MainActor
protocol ReviewConflictsDelegate: AnyObject, ReviewFlow {
    /// True when Review offers Merge for the copy.
    func canMerge(_ workspace: WorkspaceModel) -> Bool
    /// True when an agent other than `caller` works or waits in `workspace`.
    func hasWorkingAgent(in workspace: WorkspaceModel, besides caller: String?) -> Bool
    /// The review of the repository of a project of a workspace of several repositories that `facts` stopped in.
    func memberReview(of facts: ConflictFacts) -> ReviewStore?
    /// The workspace of several repositories `workspace` is a project of, with its review.
    func groupHolding(_ workspace: WorkspaceModel) -> (review: ReviewStore, group: WorkspaceModel)?
    /// Reads what a Merge of `workspace` goes by.
    func mergeFacts(of workspace: WorkspaceModel) async throws -> MergeFacts?
    /// Runs the user's merge in this Mac's host: the dialog shown as `generation` asked for it.
    @discardableResult
    func merge(
        _ facts: MergeFacts,
        way: MergeWay,
        deleteAfter: Bool,
        generation: Int,
        synced: SyncedChoices?
    ) async -> MergeEnd
}

/// The Conflicts dialog of a review: Resolve myself, the choices made in it, Merge…, Abort, Skip and the merge
/// that ends it.
@MainActor
@Observable
package final class ReviewConflicts {
    /// The Conflicts dialog of each workspace as it was last shown, by ``ReviewStore/key(_:)``: Close keeps what was
    /// resolved, and Resolve… opens it again; the synced files' choices live only here.
    @ObservationIgnored var conflictSessions: [String: ConflictsFacts] = [:]
    @ObservationIgnored private(set) weak var project: ProjectStore?
    /// The review whose conflicts these are.
    @ObservationIgnored weak var delegate: (any ReviewConflictsDelegate)?

    init(project: ProjectStore) {
        self.project = project
    }
}

extension ReviewConflicts: ReviewFlowPart {
    var flow: (any ReviewFlow)? { delegate }
}
