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
    /// The merges of the review: Conflicts ends in one.
    var finish: ReviewFinish { get }
}

@MainActor
protocol ReviewConflictsProject: AnyObject {
    var services: StoreServices { get }
    func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget
    var finishClaims: any ReviewFinishClaims { get }
    var stoppedOperations: any ReviewStoppedOperations { get }
    var syncedConflicts: any ReviewSyncedConflicts { get }
    func nestedWorktrees(in copy: URL) -> [String]
}

extension ProjectStore: ReviewConflictsProject {
    var stoppedOperations: any ReviewStoppedOperations { gitState }
    var syncedConflicts: any ReviewSyncedConflicts { agentCopies }
}

@MainActor
protocol ReviewStoppedOperations: AnyObject {
    func changesSinceStop(_ operation: GitOperation, in copy: WorkspaceModel) async -> Int?
    func abortOperation(_ operation: GitOperation, in copy: WorkspaceModel) async -> String?
    func continueOperation(_ operation: GitOperation, in copy: WorkspaceModel) async -> String?
    func skipOperation(_ operation: GitOperation, in copy: WorkspaceModel) async -> String?
}

extension ProjectGitState: ReviewStoppedOperations {}

@MainActor
protocol ReviewSyncedConflicts: AnyObject {
    func agentFileMergeConflicts(of copy: WorkspaceModel) async -> [ConflictFile]
    func agentFileVersions(of path: String, in copy: WorkspaceModel) async -> AgentFileVersions?
}

extension AgentCopies: ReviewSyncedConflicts {}

/// The Conflicts dialog of a review: Resolve myself, the choices made in it, Merge…, Abort, Skip and the merge
/// that ends it.
@MainActor
@Observable
package final class ReviewConflicts {
    /// The Conflicts dialog of each workspace as it was last shown, by ``ReviewStore/key(_:)``: Close keeps what was
    /// resolved, and Resolve… opens it again; the synced files' choices live only here.
    @ObservationIgnored var conflictSessions: [String: ConflictsFacts] = [:]
    @ObservationIgnored private(set) weak var project: (any ReviewConflictsProject)?
    /// The review whose conflicts these are.
    @ObservationIgnored weak var delegate: (any ReviewConflictsDelegate)?

    init(project: any ReviewConflictsProject) {
        self.project = project
    }
}

extension ReviewConflicts: ReviewFlowPart {
    var flow: (any ReviewFlow)? { delegate }
}
