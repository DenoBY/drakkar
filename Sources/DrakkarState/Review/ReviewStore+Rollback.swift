import DrakkarModel
import DrakkarServices
import Foundation

/// The actions of the CHANGED FILES menu: Rollback, Add to git, Delete….
extension ReviewStore {
    /// True when the last line of the Changes panel has something to show.
    ///
    /// Your branch has only the note actions there; a workspace keeps Merge and Delete workspace while
    /// it has changes or commits to merge, whatever the review compares with, and Delete workspace once
    /// merged; any copy shows it while it has notes. A commit shown is read-only: only its notes; another branch says
    /// so there. An agent's copy and an external worktree have the rest in the menu of their row.
    package var showsFooter: Bool {
        guard let target else { return false }
        if comparison.branch != nil { return true }
        if target.isMain || comparison.commit != nil { return !notebook.notes.isEmpty }
        if stoppedOperation(of: target) != nil { return true }
        guard canMerge(target) else { return !notebook.notes.isEmpty }
        let hasCommits = !(targetFacts?.commits.isEmpty ?? true) || projects.contains { !$0.facts.commits.isEmpty }
        // Merge and Delete are the whole copy's, whatever project the panel picked.
        let isClean =
            (changes?.allFiles ?? []).allSatisfy(\.isKeptForNotes) && !hasCommits && !isLoading && loadError == nil
        return !isClean || isTargetMerged || !notebook.notes.isEmpty
    }

    /// The changed files of the target that `scope` covers, in tree order.
    package func files(in scope: ReviewScope) -> [ReviewFile] {
        scope.files(in: ReviewTree.ordered(changedFiles))
    }

    /// The target's files that differ: CHANGED FILES without the ones listed only for their notes.
    package var changedFiles: [ReviewFile] {
        files.filter { !$0.isKeptForNotes }
    }

    /// The file or folder `path` of the target on disk, `nil` without a target.
    package func url(of path: String) -> URL? {
        target?.path.appending(path: path)
    }

    // MARK: - Rollback

    /// The files of `files` Rollback can take back: what is not committed, untracked files left out.
    ///
    /// Rollback only ever discards uncommitted changes. In "vs" a file changed only in commits has
    /// nothing to roll back, and one with uncommitted changes is listed as git status has it. A commit or another
    /// branch shown has nothing either: they are read-only.
    package func rollbackable(_ files: [ReviewFile]) -> [ReviewFile] {
        guard !comparison.isReadOnly else { return [] }
        let files = files.filter { !$0.isKeptForNotes }
        guard comparison == .sinceBase else { return ReviewFileActions.rollbackable(files) }
        return Self.uncommitted(files, changes: targetFacts?.status.changes ?? projectChanges)
    }

    /// The files of a "vs" diff that `changes` (git status) has uncommitted changes in, with the kind
    /// and old path of those changes.
    static func uncommitted(_ files: [ReviewFile], changes: [FileChange]) -> [ReviewFile] {
        let tracked = Dictionary(
            changes.filter { $0.kind != .untracked }.map { ($0.path, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return files.compactMap { file in
            guard file.kind != .untracked, let change = tracked[file.path] else { return nil }
            var uncommitted = file
            uncommitted.kind = change.kind
            uncommitted.oldPath = change.oldPath
            return uncommitted
        }
    }

    /// Opens Rollback Changes with the files of `scope` checked; every other change is listed unchecked.
    ///
    /// The files go back to HEAD whatever the review compares with.
    package func beginRollback(_ scope: ReviewScope) async {
        guard project != nil, let changes, !isRunning else { return }
        let workspace = changes.copy
        let listed = rollbackable(ReviewTree.ordered(files))
        let checked = Set(scope.files(in: listed).map(\.path))
        guard !checked.isEmpty else { return }
        let shown: [String: FileDiff]
        do {
            shown = try await uncommittedDiffs(of: listed, in: workspace)
        } catch {
            notice = .failure(title: "Rollback not started", detail: ErrorText.of(error))
            return
        }
        // Re-check after await: the review may show other changes, or an action may have started.
        guard self.changes === changes, !isRunning else { return }
        let head = (targetFacts ?? changes.soleProject?.facts)?.status.head
        showRollback(listed, checked: checked, shown: shown, head: head, in: workspace)
    }

    /// Opens Rollback Changes on `workspace` from outside Review, such as the Files tree: every uncommitted
    /// change of the copy is listed, the files of `scope` checked.
    ///
    /// The copy's changes are read here, whatever Review shows; the files go back to HEAD.
    package func beginRollback(_ scope: ReviewScope, in workspace: WorkspaceModel) async {
        guard let project, !isRunning else { return }
        let listed: [ReviewFile]
        let shown: [String: FileDiff]
        let head: String?
        do {
            (listed, head) = try await uncommittedFiles(of: workspace)
            shown = try await uncommittedDiffs(of: listed, in: workspace)
        } catch {
            notice = .failure(title: "Rollback not started", detail: ErrorText.of(error))
            return
        }
        let checked = Set(scope.files(in: listed).map(\.path))
        // Re-check after await: the copy may be gone, or an action may have started.
        guard !checked.isEmpty, !isRunning, project.workspace(at: workspace.path) === workspace else { return }
        showRollback(listed, checked: checked, shown: shown, head: head, in: workspace)
    }

    private func showRollback(
        _ listed: [ReviewFile],
        checked: Set<String>,
        shown: [String: FileDiff],
        head: String?,
        in workspace: WorkspaceModel
    ) {
        guard let project else { return }
        let status = workspace.isMain || project.tabs(for: workspace).isEmpty ? nil : project.status(of: workspace)
        show(
            .rollback(
                RollbackFacts(
                    workspace: workspace,
                    name: name(of: workspace),
                    files: listed,
                    checked: checked,
                    revision: "HEAD",
                    head: head.map { String($0.prefix(7)) },
                    busyAgent: status?.isBusy == true ? status : nil,
                    shown: shown
                )
            )
        )
    }

    /// The tracked files of `workspace` with uncommitted changes, in tree order, and the commit they go
    /// back to; a copy of several repositories has one only while it holds a single project.
    private func uncommittedFiles(of workspace: WorkspaceModel) async throws -> (files: [ReviewFile], head: String?) {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let places = project.projects(of: workspace)
        var files: [ReviewFile] = []
        var heads: [String?] = []
        for place in places.isEmpty ? [nil] : places.map(Optional.some) {
            let folder = place?.folder ?? workspace.path
            heads.append(try await git.status(in: folder).head)
            for diff in try await git.diff(.workingTree, paths: [], contextLines: 0, in: folder) {
                var file = ReviewFile(diff)
                if let place {
                    file.path = place.prefixed(diff.change).path
                    file.oldPath = place.prefixed(diff.change).oldPath
                    file.projectPrefix = place.prefix
                }
                files.append(file)
            }
        }
        let tree = places.count > 1 ? places.map { ReviewTreeProject(name: $0.name, prefix: $0.prefix, base: nil) } : []
        return (ReviewTree.ordered(files, projects: tree), heads.count == 1 ? heads[0] : nil)
    }

    /// The uncommitted changes of `files` by path: what a rollback to HEAD discards.
    ///
    /// Git pairs renames only among the paths it is given, so both reads that are compared take the
    /// same files. A binary file's diff says only that it differs, so a rewrite of one is not seen.
    /// In a copy of several repositories each project's git reads its own files.
    private func uncommittedDiffs(of files: [ReviewFile], in workspace: WorkspaceModel) async throws
        -> [String: FileDiff]
    {
        guard let project else { throw CancellationError() }
        let groups = byRepository(files, in: workspace)
        var found: [FileDiff] = []
        for (place, files) in groups {
            let diffs = try await project.services.git.diff(
                .workingTree,
                paths: ReviewFileActions.gitPaths(files),
                contextLines: 0,
                in: place?.folder ?? workspace.path
            )
            found += diffs.map { diff in
                var diff = diff
                diff.change = place?.prefixed(diff.change) ?? diff.change
                return diff
            }
        }
        return Dictionary(found.map { ($0.change.path, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Rolls the checked files of the open Rollback dialog back.
    ///
    /// Cannot be undone.
    /// - Parameters:
    ///   - paths: Checked files of the dialog.
    ///   - deletingAdded: Also delete from disk the files that leave git.
    package func runRollback(_ paths: Set<String>, deletingAdded: Bool) async {
        guard case .rollback(let facts) = dialog, let project, !paths.isEmpty, !isRunning else { return }
        deletesAddedCopies = deletingAdded
        isRunning = true
        defer { isRunning = false }
        closeDialog()
        let checked = facts.files.filter { paths.contains($0.path) }
        do {
            // The agent may have written a checked file since the dialog opened: that edit is not
            // what the user chose to discard.
            let now = try await uncommittedDiffs(of: facts.files, in: facts.workspace)
            let changed = checked.filter { now[$0.path] != facts.shown[$0.path] }
            guard changed.isEmpty else {
                notice = .failure(
                    title: "Nothing rolled back",
                    detail: "\(changed.map(\.name).joined(separator: ", ")) changed since the dialog opened. "
                        + "Open it again."
                )
                await refreshAfterChange()
                return
            }
            // In a copy of several repositories each project rolls back its own files.
            for (place, files) in byRepository(checked, in: facts.workspace) {
                try await project.services.git.rollback(
                    paths: ReviewFileActions.gitPaths(files),
                    to: facts.revision,
                    deletingAdded: deletingAdded,
                    in: place?.folder ?? facts.workspace.path
                )
            }
        } catch {
            notice = .failure(title: "Rollback failed", detail: ErrorText.of(error))
        }
        await refreshAfterChange()
    }

    // MARK: - Add to git

    /// Starts tracking the untracked files of `scope`.
    package func addToGit(_ scope: ReviewScope) async {
        guard let project, let workspace = target, !isRunning, !comparison.isReadOnly else { return }
        let untracked = ReviewFileActions.untracked(files(in: scope))
        guard !untracked.isEmpty else { return }
        isRunning = true
        defer { isRunning = false }
        do {
            for (place, files) in byRepository(untracked, in: workspace) {
                try await project.services.git.add(paths: files.map(\.path), in: place?.folder ?? workspace.path)
            }
        } catch {
            notice = .failure(title: "Not added to git", detail: ErrorText.of(error))
        }
        await refreshAfterChange()
    }

    // MARK: - Delete

    /// Asks before moving the changed files of `scope` to the Trash; the files of a commit or another branch shown
    /// are not the copy's to delete.
    package func beginTrash(_ scope: ReviewScope) {
        guard let workspace = target, !isRunning, !comparison.isReadOnly else { return }
        let found = files(in: scope).filter { $0.kind != .deleted }
        guard !found.isEmpty else { return }
        let folder: String? =
            switch scope {
            case .folder(let path), .unversionedFolder(let path): path
            case .file, .unversioned, .projectUnversioned, .project, .all: nil
            }
        show(.trash(TrashFacts(workspace: workspace, files: found, folder: folder)))
    }

    /// Moves the files of the open Delete… confirmation to the Trash.
    package func runTrash() async {
        guard case .trash(let facts) = dialog, let trash = services?.trash, !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        closeDialog()
        for file in facts.files {
            do {
                try await trash(facts.workspace.path.appending(path: file.path))
            } catch {
                notice = .failure(
                    title: "Could not move \(file.name) to the Trash",
                    detail: FilesStore.describe(error)
                )
                break
            }
        }
        await refreshAfterChange()
    }

    /// Reads git again after an action changed the copy, as after a change made outside Drakkar.
    func refreshAfterChange() async {
        await project?.refreshGit()
        // The projects of a folder of several are read by stores of their own.
        for place in targetProjects {
            if let store = project?.reviewedRepository(of: place), store !== project { await store.refreshGit() }
        }
        if target != nil { reload() }
    }
}
