import DrakkarModel

/// A notice for the bottom right of the window.
package enum ProjectNotice: Sendable, Hashable {
    /// `git init` ran; offers Commit….
    case gitInitialized(branch: String)
    /// Something went wrong that has no place of its own.
    case failure(title: String, detail: String)
    case failureNamingProject(title: String, detail: String, project: String, detailUnderProject: String)
    /// Something done that has no place of its own.
    case done(title: String, detail: String)
    /// Fetch and refresh of the Git log could not fetch: a line per remote that failed, `Couldn’t fetch origin:
    /// Could not resolve host: github.com`, after `api · ` in a folder of several repositories.
    case fetchFailed(lines: [String])
    /// Merge, Rebase or Cherry-pick of the Git log stopped in the main checkout and waits: `Merge stopped on
    /// conflicts`, with Resolve in Commit.
    case operationStopped(GitOperation)
    /// Drakkar removed an agent's child workspace merged into its parent: `login-form merged into
    /// login-redirect · removed`, with Undo while its folders are in the trash. `into` is the name of the
    /// target, by which the history finds the merge it follows.
    case removedMerged(title: String, into: String, undo: DeleteUndo)
    /// Clean up moved an agent row's clean copies to the trash: `Deleted 28 clean agent worktrees`,
    /// with the copies that changed since the confirmation and stayed, and Undo while they are there.
    case removedCopies(title: String, detail: String?, isPartial: Bool, undo: DeleteUndo)
    /// What a rename in the Files tree did to the references of what it renamed.
    case fileRename(FileRenameOutcome)
    /// What Send to <machine> of the Files tree did.
    case filesSent(FilesSentNotice)
    /// Git › Add to .gitignore or Add to .git/info/exclude of the Files tree wrote its line.
    case ignoreAdded(IgnoreAddedNotice)
}
