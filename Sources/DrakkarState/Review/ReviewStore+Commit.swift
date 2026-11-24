import DrakkarModel
import DrakkarServices
import Foundation

/// A commit a copy shows in Review in place of its changes: Open in Review of the Git log.
struct OpenCommit {
    var commit: Commit
    /// The file last shown in the commit, `nil` before one is.
    var file: String?
    /// The parent of a merge commit it is shown against, from its group in the Git log; `nil` for the first.
    var parent: String?
}

/// Review of one commit from the Git log, read-only: its files against its first parent, notes on its lines.
///
/// The commit belongs to the copy it opened in, one per copy; the copy's own view stays as it was and comes back
/// with the × of the commit chip. It does not outlive the project.
extension ReviewStore {
    /// The commit Review shows in place of the target's changes, `nil` for the changes.
    package var shownCommit: Commit? {
        comparison.commit
    }

    /// The parent of the shown merge commit its diff is against, when it is not the first: a file of a parent's
    /// group in the Git log opened it.
    package var shownCommitParent: String? {
        guard comparison.commit != nil, let target else { return nil }
        return openCommits[Self.key(target)]?.parent
    }

    /// Shows `commit` against its parent in the Review of `workspace`, switching the window to it; another
    /// commit open there gives way to it.
    ///
    /// - Parameters:
    ///   - workspace: The copy whose Review shows it and whose agent its notes go to.
    ///   - commit: The commit.
    ///   - file: A file of the commit to show first, its path inside the commit's repository; `nil` keeps the one
    ///     shown when the commit is already open, else shows the first.
    ///   - parent: The parent of a merge commit to show it against; `nil` for its first parent.
    package func review(_ workspace: WorkspaceModel, commit: Commit, file: String?, parent: String? = nil) {
        guard let project, project.repository.hasRepositories else { return }
        let key = Self.key(workspace)
        let path = file.map { commitPlace(of: commit, in: workspace).prefix + $0 }
        defer { project.show(.review) }
        if target === workspace {
            if comparison.commit == commit, openCommits[key]?.parent == parent {
                guard let path else { return }
                if targetFiles.contains(where: { $0.path == path }) { select(path) } else { request(path) }
                return
            }
            keepShownFile()
            clearShown()
            openCommits[key] = OpenCommit(commit: commit, file: path, parent: parent)
            comparison = .commit(commit)
            request(path)
            reload()
            return
        }
        openCommits[key] = OpenCommit(commit: commit, file: path, parent: parent)
        pick(workspace)
        // Set after `pick`, which drops a file asked for in the copy it leaves.
        request(path)
    }

    /// The × of the commit chip: Review shows the target's changes again as it left them, the same comparison,
    /// base and file.
    package func closeCommit() {
        guard let target, comparison.commit != nil else { return }
        let key = Self.key(target)
        openCommits[key] = nil
        clearShown()
        comparison = comparisons[key] ?? .initial(kind: target.kind)
        reload()
    }

    /// Where notes and drafts on `hash` shown in `workspace` are kept.
    static func commitKey(_ workspace: WorkspaceModel, _ hash: String) -> String {
        commitKeyPrefix(of: key(workspace)) + hash
    }

    /// The start of the keys of notes on commits of the copy with the key `copy`.
    static func commitKeyPrefix(of copy: String) -> String {
        copy + "\u{0}"
    }

    /// Reads what `commit` changed and shows it in place of the target's changes.
    func loadCommit(_ commit: Commit, of workspace: WorkspaceModel) async {
        guard let project else { return }
        let place = commitPlace(of: commit, in: workspace)
        let parent = openCommits[Self.key(workspace)]?.parent
        do {
            let found = try await project.services.git.diff(
                parent.map { .commitAgainst(commit.hash, parent: $0) } ?? .commit(commit.hash),
                paths: [],
                contextLines: Self.contextLines,
                in: place.folder
            )
            .map { diff in
                var diff = diff
                diff.change = place.prefixed(diff.change)
                return diff
            }
            // Re-check after await: the target picker, View › Review or the chip's × may have moved the review on.
            guard !Task.isCancelled, target === workspace, comparison.commit == commit else { return }
            if agentFiles != ReviewAgentFiles() { take(nil) }
            projects = []
            targetMergeRefusal = nil
            apply(found, lines: [:], facts: targetFacts, keptForNotes: [])
            commitRead = commit.hash
        } catch {
            guard !Task.isCancelled, target === workspace, comparison.commit == commit else { return }
            Self.log.error("Review failed to read a commit", error: error)
            loadError = ProjectStore.message(of: error)
            isLoading = false
        }
    }

    /// The lines of the file at `path` as `commit` left it, `nil` when they are not text or not read.
    func commitLines(_ path: String, of commit: Commit, in workspace: WorkspaceModel, isText: Bool) async -> [String]? {
        guard isText, let project else { return nil }
        let place = commitPlace(of: commit, in: workspace)
        do {
            let data = try await project.services.git.fileContents(
                place.path(of: path),
                at: .ref(commit.hash),
                in: place.folder,
                // A file past what the diff shows is read no further.
                readingAtMost: GitFileText.byteLimit + 1
            )
            return GitFileText(data: data).lines
        } catch {
            Self.log.error("Review failed to read a file of a commit", error: error)
            return nil
        }
    }

    /// The repository of `workspace` that holds `commit`, and where its files' paths start in the copy: the copy
    /// itself in a copy of one repository; in a copy of several, the commit's project, else that project's main
    /// checkout when the copy has no worktree of it.
    func commitPlace(of commit: Commit, in workspace: WorkspaceModel) -> CopyProject {
        guard let project else {
            return CopyProject(name: "", prefix: "", folder: workspace.path, root: workspace.path)
        }
        let places = project.projects(of: workspace)
        guard !places.isEmpty else {
            return CopyProject(name: "", prefix: "", folder: workspace.path, root: workspace.path)
        }
        let own = places.first { commit.project == nil ? $0.prefix.isEmpty : $0.name == commit.project }
        if let own { return own }
        let main = project.projects(of: project.main).first { $0.name == commit.project }
        return main ?? CopyProject(name: "", prefix: "", folder: workspace.path, root: workspace.path)
    }
}
