import DrakkarCore
import DrakkarServices
import Foundation

/// The actions of the CHANGED FILES menu: Rollback, Add to git, Delete….
extension ReviewStore {
    /// True when the footer under the diff has something to show.
    ///
    /// Your branch has only the note actions there; a workspace keeps Merge and Delete workspace while
    /// it has changes, and Delete workspace once merged.
    package var showsFooter: Bool {
        guard let target else { return false }
        if target.isMain { return !notes.isEmpty }
        let isClean = files.isEmpty && !isLoading && loadError == nil
        return !isClean || isTargetMerged
    }

    /// The changed files of the target that `scope` covers, in tree order.
    package func files(in scope: ReviewScope) -> [ReviewFile] {
        scope.files(in: ReviewTree.ordered(files))
    }

    /// The file or folder `path` of the target on disk, `nil` without a target.
    package func url(of path: String) -> URL? {
        target?.path.appending(path: path)
    }

    // MARK: - Rollback

    /// Opens Rollback Changes with the files of `scope` checked; every other change is listed unchecked.
    package func beginRollback(_ scope: ReviewScope) async {
        guard let project, let workspace = target, !isRunning else { return }
        let listed = ReviewFileActions.rollbackable(ReviewTree.ordered(files))
        let checked = Set(ReviewFileActions.rollbackable(scope.files(in: listed)).map(\.path))
        guard !checked.isEmpty else { return }
        let base = mainBranch
        let revision: String?
        do {
            revision = try await rollbackRevision(of: workspace)
        } catch {
            notice = .failure(title: "Rollback not started", detail: ProjectStore.message(of: error))
            return
        }
        // Re-check after await: the review may have moved to another copy.
        guard target === workspace else { return }
        guard let revision else {
            notice = .failure(
                title: "Rollback not started",
                detail: "\(workspace.name) has no commit in common with \(base)."
            )
            return
        }
        let status = workspace.isMain || project.tabs(for: workspace).isEmpty ? nil : project.status(of: workspace)
        show(
            .rollback(
                RollbackFacts(
                    workspace: workspace,
                    name: name(of: workspace),
                    files: listed,
                    checked: checked,
                    revision: revision,
                    head: workspace.isMain ? targetFacts?.status.head.map { String($0.prefix(7)) } : nil,
                    base: base,
                    busyAgent: status == .working || status == .needsYou ? status : nil
                )
            )
        )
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
            try await project.services.git.rollback(
                paths: ReviewFileActions.gitPaths(checked),
                to: facts.revision,
                deletingAdded: deletingAdded,
                in: facts.workspace.path
            )
        } catch {
            notice = .failure(title: "Rollback failed", detail: ProjectStore.message(of: error))
        }
        await refreshAfterChange()
    }

    // MARK: - Add to git

    /// Starts tracking the untracked files of `scope`.
    package func addToGit(_ scope: ReviewScope) async {
        guard let project, let workspace = target, !isRunning else { return }
        let paths = ReviewFileActions.untracked(files(in: scope)).map(\.path)
        guard !paths.isEmpty else { return }
        isRunning = true
        defer { isRunning = false }
        do {
            try await project.services.git.add(paths: paths, in: workspace.path)
        } catch {
            notice = .failure(title: "Not added to git", detail: ProjectStore.message(of: error))
        }
        await refreshAfterChange()
    }

    // MARK: - Delete

    /// Asks before moving the changed files of `scope` to the Trash.
    package func beginTrash(_ scope: ReviewScope) {
        guard let workspace = target, !isRunning else { return }
        let found = files(in: scope).filter { $0.kind != .deleted }
        guard !found.isEmpty else { return }
        let folder: String? =
            switch scope {
            case .folder(let path), .unversionedFolder(let path): path
            case .file, .unversioned, .all: nil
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

    /// What a rollback in `workspace` goes back to: `HEAD` of your branch, where a workspace left main
    /// (the left side of its review); `nil` when the workspace has no commit in common with main.
    func rollbackRevision(of workspace: WorkspaceModel) async throws -> String? {
        if workspace.isMain { return "HEAD" }
        guard let project else { return nil }
        return try await project.services.git.mergeBase(mainBranch, "HEAD", in: workspace.path)
    }

    /// Reads git again after an action changed the copy, as after a change made outside Drakkar.
    func refreshAfterChange() async {
        await project?.refreshGit()
        if target != nil { reload() }
    }
}
