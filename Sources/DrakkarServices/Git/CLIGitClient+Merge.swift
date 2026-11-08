import DrakkarModel
import Foundation

/// How a merge into the checked-out branch would go, as git's trial merge finds it before anything changes.
private enum MergePlan {
    /// It stops on these paths; `withUncommittedChanges` when only the folder's uncommitted changes are in the way.
    case conflicted(paths: [String], withUncommittedChanges: Bool)
    /// It goes in cleanly; `stash` says why it puts the uncommitted changes aside, `nil` when it need not.
    case clean(stash: MergeStashReason?)
}

extension GitClient {
    /// Merges `branch` into the branch checked out in `repository`, its uncommitted changes put aside
    /// in the stash meanwhile when the merge meets them (``MergeStashReason``).
    package func merge(_ branch: String, strategy: MergeStrategy, in repository: URL) async throws -> MergeOutcome {
        try await merge(branch, named: branch, strategy: strategy, uncommitted: .stashed, in: repository)
    }

    /// Returns the merge or rebase that stopped halfway in the working copy, reading its status;
    /// `nil` when none did.
    package func operationInProgress(in repository: URL) async throws -> GitOperation? {
        try await operationInProgress(in: repository, status: nil)
    }

    /// Returns true when `target` holds everything of `revision`.
    ///
    /// It does when `revision` is in its history, or when merging `revision` into it would change no
    /// file, as after a squash.
    package func holds(_ target: String, _ revision: String, in repository: URL) async throws -> Bool {
        if try await commitCount("\(target)..\(revision)", in: repository) == 0 { return true }
        return try await holdsChanges(target, of: revision, in: repository)
    }

    /// Returns true when `target` has the changes of the commits missing from its history anyway: merging
    /// `revision` into it would change no file, as after a squash or a cherry-pick, or it has those commits by
    /// their content (``holdsPatches(_:of:in:)``), as after a cherry-pick whose files it changed again.
    package func holdsChanges(_ target: String, of revision: String, in repository: URL) async throws -> Bool {
        let merged = try await checkMerge(revision, into: target, in: repository)
        // A branch merged into itself writes its own tree: the tree `target` has now.
        if merged.isClean, let tree = merged.tree,
            try await checkMerge(target, into: target, in: repository).tree == tree
        {
            return true
        }
        return try await holdsPatches(target, of: revision, in: repository)
    }
}

extension CLIGitClient {
    package func holdsPatches(_ target: String, of revision: String, in repository: URL) async throws -> Bool {
        let cherry = try await git(["cherry", target, revision], in: repository).stdoutText
        if GitParser.cherry(cherry).holdsAll { return true }
        guard let base = try await mergeBase(target, revision, in: repository) else { return false }
        let changed = try await git(
            ["diff", "--name-only", "-z", "--no-renames", base, revision, "--"],
            in: repository
        )
        let paths = changed.stdoutText.split(separator: "\0").map(String.init)
        guard !paths.isEmpty else { return false }
        let differs = try await git(
            ["diff", "--quiet", "--no-ext-diff", target, revision] + Self.pathspec(paths),
            in: repository,
            accepting: [0, 1]
        )
        return differs.status == 0
    }

    package func checkMerge(
        _ branch: String,
        into target: String,
        in repository: URL
    ) async throws -> MergeTreeResult {
        let result = try await git(GitOutput.mergeTreeArguments + [target, branch], in: repository, accepting: [0, 1])
        var check = GitParser.mergeTree(result.stdoutText)
        // Exit status 1 is git's verdict. A conflict without a file entry of its own
        // (such as rename/delete) is still named in the messages.
        if result.status == 1, check.conflictedPaths.isEmpty {
            var paths: [String] = []
            for path in check.messages.flatMap(\.paths) where !paths.contains(path) {
                paths.append(path)
            }
            guard !paths.isEmpty else {
                throw GitError.commandFailed(command: "merge-tree", status: 1, message: "conflict without file names")
            }
            check.conflictedPaths = paths
        } else if result.status == 0 {
            check.conflictedPaths = []
        }
        return check
    }

    package func merge(
        _ branch: String,
        named name: String,
        strategy: MergeStrategy,
        uncommitted: MergeUncommitted,
        in repository: URL
    ) async throws -> MergeOutcome {
        let status = try await status(in: repository)
        guard status.head != nil else { throw GitError.noCommits }
        guard let target = status.branch else { throw GitError.detachedHead }

        let stashesAll = uncommitted == .stashedUntilRestored
        let stashes: Bool
        switch try await plan(branch, status: status, stashesAll: stashesAll, in: repository) {
        case .conflicted(let paths, let withUncommitted):
            return .conflicted(paths: paths, withUncommittedChanges: withUncommitted)
        case .clean(let reason):
            stashes = Self.stashes(uncommitted, reason: reason, hasChanges: !status.changes.isEmpty)
        }

        // Without the stash, git itself refuses a merge that would overwrite an uncommitted file.
        let stash = stashes ? try await stashUncommitted(before: name, in: repository) : nil
        let stopped: [String]?
        do {
            stopped = try await apply(branch, strategy: strategy, onto: target, in: repository)
        } catch {
            await restoreAfterFailure(stash, in: repository)
            throw error
        }
        if let stopped {
            await restoreAfterFailure(stash, in: repository)
            return .conflicted(paths: stopped, withUncommittedChanges: false)
        }
        let head = Self.trimmed(try await git(["rev-parse", "HEAD"], in: repository))
        guard let stash else { return .merged(head: head, uncommitted: .nothingToRestore) }
        if uncommitted == .stashedUntilRestored { return .merged(head: head, uncommitted: .setAside(commit: stash)) }
        return .merged(head: head, uncommitted: try await restore(stash, in: repository))
    }

    /// True when a merge puts the folder's uncommitted changes into the stash, as `uncommitted` asks.
    private static func stashes(_ uncommitted: MergeUncommitted, reason: MergeStashReason?, hasChanges: Bool) -> Bool {
        switch uncommitted {
        case .leftInPlace: false
        case .stashed: reason != nil
        case .stashedUntilRestored: hasChanges
        }
    }

    package func mergeStashReason(_ branch: String, in repository: URL) async throws -> MergeStashReason? {
        let status = try await status(in: repository)
        guard status.head != nil, status.branch != nil else { return nil }
        guard case .clean(let reason) = try await plan(branch, status: status, stashesAll: false, in: repository)
        else { return nil }
        return reason
    }

    /// Asks git's trial merge how a merge of `branch` into HEAD would go, before anything changes.
    ///
    /// - Parameters:
    ///   - branch: What goes in.
    ///   - status: The folder's status, read before.
    ///   - stashesAll: Every uncommitted change goes into the stash, whatever the merge changes, so each one must
    ///     come back cleanly after it.
    ///   - repository: The folder where the target is checked out.
    /// - Returns: The conflict that stops it, or why it puts the uncommitted changes aside.
    /// - Throws: Git's error.
    private func plan(
        _ branch: String,
        status: StatusSnapshot,
        stashesAll: Bool,
        in repository: URL
    ) async throws -> MergePlan {
        let check = try await checkMerge(branch, into: "HEAD", in: repository)
        guard check.isClean else { return .conflicted(paths: check.conflictedPaths, withUncommittedChanges: false) }
        guard let tree = check.tree else {
            throw GitError.commandFailed(command: "merge-tree", status: 0, message: "git printed no merged tree")
        }
        let reason = try await stashReason(mergedTree: tree, status: status, in: repository)
        // Changes the merge does not meet come back over it cleanly: only the others can clash.
        if reason != nil || stashesAll,
            let clash = try await uncommittedClash(with: branch, mergedTree: tree, status: status, in: repository)
        {
            return .conflicted(paths: clash, withUncommittedChanges: true)
        }
        return .clean(stash: reason)
    }

    /// Returns why a merge that makes HEAD's tree `mergedTree` puts the uncommitted changes of `status` into the
    /// stash; `nil` when it leaves them where they are.
    private func stashReason(
        mergedTree: String,
        status: StatusSnapshot,
        in repository: URL
    ) async throws -> MergeStashReason? {
        guard !status.changes.isEmpty else { return nil }
        var seen = Set<String>()
        let staged = status.changes.filter { $0.isStaged || $0.kind == .conflicted }.map(\.path)
            .filter { seen.insert($0).inserted }
        if !staged.isEmpty { return .staged(paths: staged) }
        // Without rename detection a file the merge moves counts at both of its paths.
        let changed = try await git(
            ["diff", "--name-only", "-z", "--no-renames", "HEAD", mergedTree, "--"],
            in: repository
        )
        let incoming = Set(changed.stdoutText.split(separator: "\0").map(String.init))
        // A folder meets the merge where a file the merge writes is in it, and a file where the merge writes
        // a folder in its place.
        let folders = Set(incoming.flatMap { Self.parentFolders(of: $0) })
        seen = []
        let met = status.changes.flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) }
            .map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
            .filter { path in
                incoming.contains(path) || folders.contains(path)
                    || Self.parentFolders(of: path).contains(where: incoming.contains)
            }
            .filter { seen.insert($0).inserted }
        return met.isEmpty ? nil : .changes(paths: met)
    }

    /// `a` and `a/b` for `a/b/c.txt`.
    private static func parentFolders(of path: String) -> [String] {
        let parts = path.split(separator: "/")
        return (1..<max(parts.count, 1)).map { parts.prefix($0).joined(separator: "/") }
    }

    package func mergeWithoutCheckout(
        _ branch: String,
        into target: String,
        at tip: String,
        strategy: MergeStrategy,
        in repository: URL
    ) async throws -> MergeOutcome {
        // git moves a ref under a worktree without a word, leaving its files and index behind.
        if let holder = try await worktrees(in: repository).first(where: { $0.branch == target }) {
            throw GitError.checkedOutElsewhere(branch: target, folder: holder.path)
        }
        let parents: [String]
        let message: String
        let incoming = Self.trimmed(try await git(["rev-parse", "--verify", "\(branch)^{commit}"], in: repository))
        switch strategy {
        case .mergeCommit(let text):
            parents = [tip, incoming]
            message = text ?? "Merge branch '\(branch)' into \(target)"
        case .squash(let text):
            parents = [tip]
            message = text
        case .rebase:
            throw GitError.rebaseNeedsCheckout(branch: target)
        }
        let check = try await checkMerge(incoming, into: tip, in: repository)
        guard check.isClean else { return .conflicted(paths: check.conflictedPaths, withUncommittedChanges: false) }
        guard let tree = check.tree else {
            throw GitError.commandFailed(command: "merge-tree", status: 0, message: "git printed no merged tree")
        }
        // Already in, as `git merge` finds it: no commit to make.
        if try await commitCount("\(tip)..\(incoming)", in: repository) == 0 {
            return .merged(head: tip, uncommitted: .nothingToRestore)
        }
        let commit = Self.trimmed(
            try await git(
                ["commit-tree", tree] + parents.flatMap { ["-p", $0] } + ["-F", "-"],
                in: repository,
                input: Data(message.utf8)
            )
        )
        // The old value makes it a compare-and-swap: git refuses should the branch move after the check.
        try await git(
            ["update-ref", "-m", "Drakkar: merge \(branch)", "refs/heads/\(target)", commit, tip],
            in: repository
        )
        return .merged(head: commit, uncommitted: .nothingToRestore)
    }

    package func restoreUncommitted(_ stash: String, in repository: URL) async throws -> UncommittedRestore {
        try await restore(stash, in: repository)
    }

    package func undoMerge(
        into branch: String,
        merged: String,
        previous: String,
        in repository: URL
    ) async throws -> MergeUndo {
        // Only a merge made right on `previous` goes back there: a commit between them would go with it.
        guard try await revision("\(merged)^1", in: repository) == previous else { return .kept(.notMadeOnPrevious) }
        let status = try await status(in: repository)
        if status.branch == branch {
            guard status.head == merged else { return .kept(.moved(head: status.head)) }
            guard status.changes.isEmpty else { return .kept(.uncommittedChanges(paths: status.changes.map(\.path))) }
            // `--merge`, not `--hard`: a file changed after the check makes git refuse rather than lose it.
            try await git(["reset", "--merge", "--quiet", previous], in: repository)
            return .undone
        }
        if let worktree = try await worktrees(in: repository).first(where: { $0.branch == branch }) {
            return .kept(.checkedOutElsewhere(worktree.path))
        }
        let ref = "refs/heads/\(branch)"
        let tip = try await git(["rev-parse", "--verify", "--quiet", ref], in: repository, accepting: [0, 1])
        let current = tip.succeeded ? Self.trimmed(tip) : nil
        guard current == merged else { return .kept(.moved(head: current)) }
        // The old value makes it a compare-and-swap: git refuses should the branch move after the read.
        try await git(["update-ref", "-m", "Drakkar: undo merge", ref, previous, merged], in: repository)
        return .undone
    }

    /// Returns the paths where the target's uncommitted changes meet the merge, `nil` when none.
    ///
    /// Run after the committed history merged cleanly, so that putting the changes back
    /// after the merge cannot stop halfway.
    private func uncommittedClash(
        with branch: String,
        mergedTree: String,
        status: StatusSnapshot,
        in repository: URL
    ) async throws -> [String]? {
        guard !status.changes.isEmpty else { return nil }
        // `stash create` records tracked changes as a commit without touching any file.
        let snapshot = Self.trimmed(try await git(["stash", "create"], in: repository))
        if !snapshot.isEmpty {
            let check = try await checkMerge(branch, into: snapshot, in: repository)
            if !check.isClean { return check.conflictedPaths }
        }
        // An untracked file where the branch brings a file of that name blocks the restore.
        let untracked = Set(status.changes.filter { $0.kind == .untracked }.map(\.path))
        guard !untracked.isEmpty else { return nil }
        let incoming = try await git(["diff"] + GitOutput.numstatArguments + ["HEAD", mergedTree], in: repository)
        let clash = GitParser.numstat(incoming.stdoutText).map(\.path).filter(untracked.contains)
        return clash.isEmpty ? nil : clash
    }

    /// Moves every uncommitted change, untracked files included, into a stash entry.
    /// - Returns: The new stash commit, `nil` when git stashed nothing.
    private func stashUncommitted(before branch: String, in repository: URL) async throws -> String? {
        let previous = try await stashTop(in: repository)
        try await git(
            ["stash", "push", "--include-untracked", "--quiet", "--message", MergeStash.message + branch],
            in: repository
        )
        // `stash push` exits 0 without a new entry when every change is one it skips
        // (a dirty submodule, a nested repository); refs/stash is then the user's own stash.
        let current = try await stashTop(in: repository)
        return current != previous ? current : nil
    }

    package func mergeStashes(in repository: URL) async throws -> [MergeStash] {
        guard try await stashTop(in: repository) != nil else { return [] }
        return GitParser.mergeStashes(try await git(GitParser.stashArguments, in: repository).stdoutText)
    }

    /// Returns the commit of `stash@{0}`, `nil` when the stash is empty.
    func stashTop(in repository: URL) async throws -> String? {
        let top = try await git(["rev-parse", "--verify", "--quiet", "refs/stash"], in: repository, accepting: [0, 1])
        return top.succeeded ? Self.trimmed(top) : nil
    }

    private func restore(_ stash: String, in repository: URL) async throws -> UncommittedRestore {
        // Something else may have stashed meanwhile; then ours is not stash@{0} and pop would take theirs.
        guard try await stashTop(in: repository) == stash else { return .keptInStash(commit: stash) }
        let pop = try await git(["stash", "pop", "--index", "--quiet"], in: repository, accepting: [0, 1])
        return pop.succeeded ? .restored : .keptInStash(commit: stash)
    }

    /// Puts the uncommitted changes in `stash` back after a merge that changed nothing.
    private func restoreAfterFailure(_ stash: String?, in repository: URL) async {
        guard let stash else { return }
        do {
            _ = try await restore(stash, in: repository)
        } catch {
            // What stopped the merge is the one to report; the changes are still in the stash.
            Self.log.error("Restoring stash after a failed merge: \(String(describing: error))")
        }
    }

    /// Brings `branch` into `target`.
    /// - Returns: The files a rebase stopped on at one of the branch's commits, undone since; `nil` once the
    ///   branch is in.
    private func apply(
        _ branch: String,
        strategy: MergeStrategy,
        onto target: String,
        in repository: URL
    ) async throws -> [String]? {
        switch strategy {
        case .mergeCommit(let message):
            let messageArguments = message.map { ["-m", $0] } ?? []
            try await undoing(["merge", "--abort"], in: repository) {
                try await git(
                    ["merge", "--no-ff", "--no-edit", "--quiet"] + messageArguments + [branch],
                    in: repository
                )
            }
        case .squash(let message):
            // Staged now, after the checks and the stash: the commit would take them and `reset --merge` lose them.
            let staged = try await git(["diff", "--cached", "--quiet"], in: repository, accepting: [0, 1])
            guard staged.succeeded else { throw GitError.stagedChanges }
            // A failed squash leaves only staged changes and no MERGE_HEAD, so `merge --abort` cannot undo it.
            try await undoing(["reset", "--merge"], in: repository) {
                try await git(["merge", "--squash", "--quiet", branch], in: repository)
                try await git(["commit", "--quiet", "--file=-"], in: repository, input: Data(message.utf8))
            }
        case .rebase(let worktree):
            // `--no-autostash`, whatever `rebase.autoStash` says: git refuses a worktree with uncommitted
            // changes rather than set them aside in the shared stash, where a conflict putting them back
            // would leave them.
            var stopped: [String] = []
            do {
                try await undoing(["rebase", "--abort"], in: worktree) {
                    do {
                        try await git(["rebase", "--no-autostash", "--quiet", target], in: worktree)
                    } catch {
                        // Commits can conflict one by one where the whole branch merges cleanly: such a stop
                        // is a conflict, read before the abort undoes it.
                        stopped = (try? await rebaseConflicts(in: worktree)) ?? []
                        throw error
                    }
                }
            } catch {
                if stopped.isEmpty { throw error }
                return stopped
            }
            try await git(["merge", "--ff-only", "--quiet", branch], in: repository)
        }
        return nil
    }

    /// The files a rebase stopped on in `worktree`; none when no rebase stopped there.
    private func rebaseConflicts(in worktree: URL) async throws -> [String] {
        guard case .rebase = try await stoppedKind(in: worktree) else { return [] }
        var seen = Set<String>()
        return try await status(in: worktree).unmerged.map(\.path).filter { seen.insert($0).inserted }
    }

    /// Runs `body`; when it throws, runs `cleanup` in `folder` and rethrows the original error.
    private func undoing(
        _ cleanup: [String],
        in folder: URL,
        _ body: () async throws -> Void
    ) async throws {
        do {
            try await body()
        } catch {
            let undo = try? await git(cleanup, in: folder, accepting: [0, 1, 128])
            if undo?.succeeded != true {
                Self.log.error(
                    "git \(cleanup.joined(separator: " "), privacy: .public) after a failed merge did not succeed"
                )
            }
            throw error
        }
    }
}
