import DrakkarCore
import Foundation

/// The AGENT FILES section of a review target: its changed agent files and the conflicts among them.
package struct ReviewAgentFiles: Sendable, Hashable {
    /// The changed files in the order the tree lists them; a conflicted one has the kind `.conflicted`.
    package var files: [ReviewFile] = []
    /// Files a carry could not write because the base changed them too, by path.
    package var conflicts: [String: AgentFileConflict] = [:]
    /// The name of the checkout they go back to: `main`, a parent workspace's name.
    package var baseName = ""

    package init(files: [ReviewFile] = [], conflicts: [String: AgentFileConflict] = [:], baseName: String = "") {
        self.files = files
        self.conflicts = conflicts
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
    /// that agreed version, and the conflicts still open; `nil` when they are not synced.
    func readAgentFiles(of workspace: WorkspaceModel) async -> AgentFilesRead? {
        guard let project, let summary = await project.agentFilesSummary(of: workspace) else { return nil }
        let conflicts = Dictionary(summary.conflicts.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let paths = Set(summary.copyChanges.map(\.path)).union(conflicts.keys).sorted()
        var files: [ReviewFile] = []
        var diffs: [String: (diff: FileDiff, lines: [String]?)] = [:]
        for path in paths {
            // A newer read replaced this one.
            guard !Task.isCancelled else { return nil }
            guard let versions = await project.agentFileVersions(of: path, in: workspace) else { continue }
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
        let section = ReviewAgentFiles(
            files: ReviewTree.ordered(files),
            conflicts: conflicts,
            baseName: project.agentFilesBaseName(of: workspace) ?? ""
        )
        return AgentFilesRead(section: section, diffs: diffs)
    }

    /// Shows what a read of the agent files found; `nil` empties the section.
    func take(_ read: AgentFilesRead?) {
        let section = read?.section ?? ReviewAgentFiles()
        if agentFiles != section { agentFiles = section }
        agentDiffs = read?.diffs ?? [:]
    }

    /// Carry agent files: copies the target's agent-file edits into its base now, for a squash or rebase
    /// Drakkar cannot see; a file the base changed in the same lines stays a conflict.
    package func carryAgentFiles() async {
        guard let project, let target, !target.isMain else { return }
        await project.carryAgentFiles(of: target, .toBase)
        reload()
    }

    /// Update project in the conflict strip: brings the base's edits of the agent file in the diff into the
    /// target's copy, the lines both changed between conflict markers.
    package func bringBaseIntoAgentFile() async {
        guard let project, let target, let conflict = selectedAgentConflict else { return }
        await project.joinAgentFileIntoCopy(conflict, in: target)
        reload()
    }
}
