import DrakkarModel
import Foundation
import Observation

/// What the merges and removals of a project's workspaces need from the project.
@MainActor
protocol WorkspaceRemovalsDelegate: AnyObject {
    /// True once the project closed: it checks no more children.
    var isClosed: Bool { get }
    /// Asks this Mac's host whether the listed agent's child whose normalized path is `key` is merged, and marks what
    /// it found.
    func checkMerged(childAt key: String) async
    /// Notes that the merge checks in line ran: what they found may free the Inbox's points.
    func mergeChecksEnded()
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
    @ObservationIgnored var finishingByUser: Set<String> = []
    /// Worktrees a removal plan tears down, removes or drops while it is under way, by normalized path.
    @ObservationIgnored var removingWorktrees: Set<String> = []
    /// Merged children this Mac's host is removing once the window retired their tabs, by normalized path.
    @ObservationIgnored var removingMerged: [String: RemovingMerged] = [:]
    /// Agents' child workspaces to check for a merge into their parent, by normalized path.
    @ObservationIgnored private var pendingMergeChecks: Set<String> = []
    @ObservationIgnored var mergeCheckTask: Task<Void, Never>?
    /// The project whose workspaces these are.
    @ObservationIgnored weak var delegate: (any WorkspaceRemovalsDelegate)?

    /// True while a removal plan takes down the folder at the normalized path `key` or one it lies in.
    func removesFolder(around key: String) -> Bool {
        removingWorktrees.contains { PathKey.isWithin(key, $0) }
    }

    /// Puts the agents' children at `keys`, normalized paths, in line for the check of their merge.
    func queueMergeChecks(_ keys: [String]) {
        guard delegate?.isClosed == false, !keys.isEmpty else { return }
        pendingMergeChecks.formUnion(keys)
        guard mergeCheckTask == nil else { return }
        // Holds the store only while one child is checked; closing the project cancels it.
        mergeCheckTask = Task { [weak self] in
            while !Task.isCancelled, let key = self?.pendingMergeChecks.popFirst() {
                await self?.delegate?.checkMerged(childAt: key)
            }
            guard !Task.isCancelled else { return }
            self?.mergeCheckTask = nil
            self?.delegate?.mergeChecksEnded()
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
