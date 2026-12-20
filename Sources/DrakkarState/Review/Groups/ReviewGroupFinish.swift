import DrakkarModel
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
    @ObservationIgnored private(set) weak var project: ProjectStore?
    @ObservationIgnored private(set) weak var center: ReviewCenter?
    @ObservationIgnored private(set) weak var app: AppStore?
    /// The review whose workspaces these are.
    @ObservationIgnored weak var delegate: (any ReviewGroupFinishDelegate)?

    init(project: ProjectStore, center: ReviewCenter, finish: ReviewFinish) {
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
