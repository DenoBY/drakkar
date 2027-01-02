import DrakkarModel
import Foundation

/// The SYNCED FILES section of a review target: its changed agent files, the conflicts among them and
/// the files a side could not read.
package struct ReviewAgentFiles: Sendable, Hashable {
    /// The changed files in the order the tree lists them; a conflicted one has the kind `.conflicted`,
    /// an unreadable one is listed without a diff.
    package var files: [ReviewFile] = []
    /// Files a carry could not write because the base changed them too, by path.
    package var conflicts: [String: AgentFileConflict] = [:]
    /// Files and folders the workspace, its base or the snapshot could not read, whichever side it was.
    package var unreadable: Set<String> = []
    /// Why the comparison itself broke, with no files listed; `nil` when it read.
    ///
    /// Not shown: the row only says `could not be read`; agents get the reason from `workspace_info`.
    package var failure: String?
    /// The name of the checkout they go back to: `main`, a parent workspace's name.
    package var baseName = ""

    package init(
        files: [ReviewFile] = [],
        conflicts: [String: AgentFileConflict] = [:],
        unreadable: Set<String> = [],
        failure: String? = nil,
        baseName: String = ""
    ) {
        self.files = files
        self.conflicts = conflicts
        self.unreadable = unreadable
        self.failure = failure
        self.baseName = baseName
    }

    package var isEmpty: Bool { files.isEmpty && failure == nil }

    /// The file at `path`, `nil` when it is not listed.
    package func file(_ path: String?) -> ReviewFile? {
        path.flatMap { path in files.first { $0.path == path } }
    }
}

extension ReviewStore {
    /// Carry synced files: copies the target's agent-file edits into its base now, for a squash or rebase
    /// Drakkar cannot see; a file the base changed in the same lines stays a conflict.
    package func carryAgentFiles() async {
        guard let project, let target, !target.isMain else { return }
        await project.reviewAgentFiles.carryAgentFiles(of: target, .toBase, byUser: true)
        reload()
    }

    /// Brings the base's edits of a file not carried into the copy of `changes`, the lines both changed between
    /// conflict markers.
    package func bringBase(into conflict: AgentFileConflict, of changes: ReviewChanges) async {
        guard let project else { return }
        await project.reviewAgentFiles.joinAgentFileIntoCopy(conflict, in: changes.copy)
        reload()
    }
}
