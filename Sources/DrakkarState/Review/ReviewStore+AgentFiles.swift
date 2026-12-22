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

    /// The file at `path`, `nil` when it is not listed.
    package func file(_ path: String?) -> ReviewFile? {
        path.flatMap { path in files.first { $0.path == path } }
    }

    /// The first file, unless `skipped`: what a review with no code file to show shows.
    func firstUnless(_ skipped: Bool) -> ReviewFile? {
        skipped ? nil : files.first
    }
}

extension ReviewStore {
    /// What a read of the target's agent files found: the section and each file's diff and lines.
    struct AgentFilesRead {
        var section: ReviewAgentFiles
        var diffs: [String: (diff: FileDiff, lines: [String]?)]
    }

    /// The conflict of the agent file in the diff, `nil` for any other file.
    package var selectedAgentConflict: AgentFileConflict? {
        selection.flatMap { selection in
            agentFiles.file(selection.file.path) == nil ? nil : agentFiles.conflicts[selection.file.path]
        }
    }

    /// Reads the agent files `workspace` changed since it last agreed with its base, each diffed against
    /// that agreed version, the conflicts still open and the files a side could not read; `nil` when they
    /// are not synced, a section without files when they could not be compared.
    func readAgentFiles(of workspace: WorkspaceModel) async -> AgentFilesRead? {
        guard let project else { return nil }
        let summary: AgentFilesSummary
        switch await project.reviewAgentFiles.agentFilesSummary(of: workspace) {
        case .notSynced:
            return nil
        case .failed(let reason):
            let section = ReviewAgentFiles(
                failure: reason,
                baseName: project.reviewAgentFiles.agentFilesBaseName(of: workspace) ?? ""
            )
            return AgentFilesRead(section: section, diffs: [:])
        case .read(let read):
            summary = read
        }
        let unreadable = AgentFilePaths.outermost(summary.unreadable.map(\.path))
        let conflicts = Dictionary(summary.conflicts.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let paths = Set(summary.copyChanges.map(\.path)).union(conflicts.keys)
            .filter { path in !unreadable.contains { PathKey.isWithin(path, $0) } }
            .sorted()
        var files: [ReviewFile] = []
        var diffs: [String: (diff: FileDiff, lines: [String]?)] = [:]
        for path in paths {
            // A newer read replaced this one.
            guard !Task.isCancelled else { return nil }
            guard let versions = await project.reviewAgentFiles.agentFileVersions(of: path, in: workspace) else {
                continue
            }
            let made = AgentFileDiff.make(
                path: path,
                agreed: versions.snapshot,
                current: versions.copy,
                contextLines: Self.contextLines
            )
            var file = ReviewFile(made.diff)
            if conflicts[path] != nil { file.kind = .conflicted }
            files.append(file)
            diffs[path] = made
        }
        // No diff: what the side holds is unknown, and a folder's files are not even listed.
        files += unreadable.map { ReviewFile(path: $0, kind: .modified, additions: 0, deletions: 0) }
        let section = ReviewAgentFiles(
            files: ReviewTree.ordered(files),
            conflicts: conflicts,
            unreadable: unreadable,
            baseName: project.reviewAgentFiles.agentFilesBaseName(of: workspace) ?? ""
        )
        return AgentFilesRead(section: section, diffs: diffs)
    }

    /// Shows what a read of the agent files found; `nil` empties the section.
    func take(_ read: AgentFilesRead?) {
        let section = read?.section ?? ReviewAgentFiles()
        if agentFiles != section { agentFiles = section }
        agentDiffs = read?.diffs ?? [:]
    }

    /// Carry synced files: copies the target's agent-file edits into its base now, for a squash or rebase
    /// Drakkar cannot see; a file the base changed in the same lines stays a conflict.
    package func carryAgentFiles() async {
        guard let project, let target, !target.isMain else { return }
        await project.reviewAgentFiles.carryAgentFiles(of: target, .toBase, byUser: true)
        reload()
    }

    /// Update project in the conflict strip: brings the base's edits of the agent file in the diff into the
    /// target's copy, the lines both changed between conflict markers.
    package func bringBaseIntoAgentFile() async {
        guard let project, let target, let conflict = selectedAgentConflict else { return }
        await project.reviewAgentFiles.joinAgentFileIntoCopy(conflict, in: target)
        reload()
    }
}
