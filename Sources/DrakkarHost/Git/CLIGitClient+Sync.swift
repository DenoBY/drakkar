import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CLIGitClient {
    package func fetch(in repository: URL) async throws {
        // `--no-write-fetch-head`: a background fetch must not replace the FETCH_HEAD a running pull checks its
        // stopped merge or rebase against.
        try await remoteGit(["fetch", "--all", "--prune", "--quiet", "--no-write-fetch-head"], in: repository)
    }

    package func cloneWithoutCheckout(_ url: String, into folder: URL) async throws {
        try await git(
            [
                "clone", "--depth", "1", "--no-checkout", "--no-recurse-submodules", "--quiet", "--", url,
                folder.path(percentEncoded: false),
            ],
            in: folder.deletingLastPathComponent(),
            timeout: Self.networkTimeout,
            // No repository yet: one the parent folder is in has a config of its own, not the clone's.
            environment: await remoteEnvironment(nil)
        )
    }

    /// The longest `ls-tree` record read before the listing counts as not one: a path git writes is far shorter.
    static let treeRecordLimit = 1 << 20

    package func symbolicLinks(_ paths: [String], at revision: String, in repository: URL) async throws
        -> Set<String>
    {
        guard !paths.isEmpty else { return [] }
        let listed = try await git(["ls-tree", "-z", "--full-tree", revision] + Self.pathspec(paths), in: repository)
        return GitParser.symbolicLinks(listed.stdoutText)
    }

    package func treeSize(in repository: URL, stoppingPast limit: GitTreeSize) async throws -> GitTreeSize {
        let arguments = GitParser.treeSizeArguments
        let request = gitRequest(arguments, in: repository, timeout: Self.networkTimeout)
        var size = GitTreeSize(files: 0, bytes: 0)
        var pending = Data()
        var stderr = Data()
        var status: Int32 = -1
        do {
            for try await event in runner.stream(request) {
                switch event {
                case .stdout(let data):
                    pending.append(data)
                    while let end = pending.firstIndex(of: 0) {
                        size.add(record: pending[pending.startIndex..<end])
                        pending.removeSubrange(pending.startIndex...end)
                        // Ending the stream stops git: the rest of the listing is never read.
                        if size.exceeds(limit) { return size }
                    }
                    guard pending.count <= Self.treeRecordLimit else {
                        throw GitError.commandFailed(command: "ls-tree", status: -1, message: "unexpected output")
                    }
                case .stderr(let data):
                    if stderr.count < Self.treeRecordLimit { stderr.append(data) }
                case .exited(let code):
                    status = code
                }
            }
        } catch {
            throw Self.gitError(error, arguments)
        }
        try Task.checkCancellation()
        guard status == 0 else {
            throw GitError.commandFailed(command: "ls-tree", status: status, message: Self.firstLine(stderr.lossyUTF8))
        }
        return size
    }

    package func checkoutHead(in repository: URL) async throws {
        // LFS smudge filters fetch while checking out.
        try await remoteGit(["checkout", "--quiet", "--force", "HEAD"], in: repository)
    }

    package func pull(_ mode: PullMode, from source: UpstreamRef?, in repository: URL) async throws
        -> UncommittedRestore
    {
        // Undoing a stop below must never undo a merge or rebase the user started.
        if try await isMerging(in: repository) { throw GitError.mergeInProgress }
        if try await isRebasing(in: repository) { throw GitError.rebaseInProgress }
        let status = try await status(in: repository)
        let hasStashable = !status.stashablePaths.isEmpty
        let stashBefore = try await stashTop(in: repository)
        let modeFlag =
            switch mode {
            case .merge: "--no-rebase"
            case .rebase: "--rebase"
            case .fastForward: "--ff-only"
            }
        // A branch without an upstream names what to bring in: plain `git pull` has nothing to go by.
        let from = source.map { [$0.remote, "refs/heads/\($0.branch)"] } ?? []
        do {
            try await remoteGit(["pull", modeFlag, "--autostash", "--no-edit", "--quiet"] + from, in: repository)
        } catch {
            // Exit status 1 is a merge or rebase that stopped on conflicts; any other failure changed nothing.
            if case GitError.commandFailed(_, 1, _, _) = error {
                try await undoStoppedUpdate(mode, of: "FETCH_HEAD", in: repository)
            }
            throw error
        }
        return try await autostashRestore(after: stashBefore, stashed: hasStashable, in: repository)
    }

    package func update(_ mode: PullMode, onto upstream: String, in repository: URL) async throws
        -> UncommittedRestore
    {
        // Undoing a stop below must never undo a merge or rebase the user started.
        if try await isMerging(in: repository) { throw GitError.mergeInProgress }
        if try await isRebasing(in: repository) { throw GitError.rebaseInProgress }
        guard let target = try await revision("\(upstream)^{commit}", in: repository) else {
            throw GitError.commandFailed(command: "rev-parse", status: 1, message: "\(upstream) is not a commit")
        }
        let status = try await status(in: repository)
        let fastForward = try await isAncestor("HEAD", of: target, in: repository)
        if mode == .fastForward, !fastForward { throw GitError.notFastForward }
        // A branch with no commits of its own has nothing to replay: Rebase moves it forward like a merge.
        let rebases = mode == .rebase && !fastForward
        let stashes =
            rebases
            ? !status.stashablePaths.isEmpty
            : try await updateMeetsUncommitted(status, at: target, in: repository)
        // The commit read above, not the name: a background fetch may move the upstream meanwhile, and the
        // stash decision and the undo below are about this commit. A merge commit still names the upstream, as
        // git's own message for it would.
        let command =
            rebases
            ? ["rebase"]
            : mode == .merge
                ? ["merge", "--no-edit", "-m", "Merge remote-tracking branch '\(upstream)'"] : ["merge", "--ff-only"]
        let stashBefore = try await stashTop(in: repository)
        do {
            // The flag either way: the user's `merge.autoStash` or `rebase.autoStash` must not decide it.
            try await git(command + [stashes ? "--autostash" : "--no-autostash", "--quiet", target], in: repository)
        } catch {
            if case GitError.commandFailed(_, 1, _, _) = error {
                try await undoStoppedUpdate(rebases ? .rebase : .merge, of: target, in: repository)
            }
            // A commit that came after the check above: `--ff-only` refused it and changed nothing.
            if mode == .fastForward, try await !isAncestor("HEAD", of: target, in: repository) {
                throw GitError.notFastForward
            }
            throw error
        }
        return try await autostashRestore(after: stashBefore, stashed: stashes, in: repository)
    }

    /// Returns true when a merge of `target` into HEAD meets the uncommitted changes of `status`, so they go
    /// into the stash for it: something is staged, or a changed tracked file is one the update changes.
    ///
    /// Untracked files never go into the stash; git refuses an update that would overwrite one.
    func updateMeetsUncommitted(_ status: StatusSnapshot, at target: String, in repository: URL)
        async throws -> Bool
    {
        let local = status.stashablePaths
        guard !local.isEmpty else { return false }
        if status.changes.contains(where: { $0.isStaged || $0.kind == .conflicted }) { return true }
        // Without rename detection a file the update moves counts at both of its paths.
        let changed = try await git(
            ["diff", "--name-only", "-z", "--no-renames", "HEAD", target, "--"],
            in: repository
        )
        return changed.stdoutText.split(separator: "\0").contains { local.contains(String($0)) }
    }

    /// What became of the changes `--autostash` set aside, `stashed` telling whether it did.
    ///
    /// git exits 0 when the update went through but putting the changes back clashed: the stash keeps them under
    /// a new entry of its own, above `before`.
    func autostashRestore(after before: String?, stashed: Bool, in repository: URL) async throws
        -> UncommittedRestore
    {
        let after = try await stashTop(in: repository)
        if let after, after != before, try await stashSubject(in: repository) == "autostash" {
            return .keptInStash(commit: after)
        }
        return stashed ? .restored : .nothingToRestore
    }

    /// The reflog subject of `stash@{0}`: `autostash` for the entry `pull --autostash` leaves behind.
    private func stashSubject(in repository: URL) async throws -> String {
        Self.trimmed(
            try await git(["log", "--walk-reflogs", "-1", "--format=%gs", "refs/stash", "--"], in: repository)
        )
    }

    /// Undoes the merge or rebase that an update left halfway on conflicts, which also puts the autostashed
    /// changes back.
    ///
    /// Only its own: the stopped merge must be of `incoming` (`MERGE_HEAD`), the stopped rebase onto it. One that
    /// something else started meanwhile is left as it is.
    /// - Parameters:
    ///   - mode: Whether the update merged or rebased.
    ///   - incoming: What the update brought in: `FETCH_HEAD` for a pull, the upstream's commit otherwise.
    ///   - repository: The working copy.
    /// - Throws: `GitError.updateConflicted` once it is undone; nothing when there is nothing of its own to undo.
    private func undoStoppedUpdate(_ mode: PullMode, of incoming: String, in repository: URL) async throws {
        guard let fetched = try await revision(incoming, in: repository) else { return }
        let stoppedAt =
            mode == .rebase ? try await rebaseOnto(in: repository) : try await revision("MERGE_HEAD", in: repository)
        guard stoppedAt == fetched else { return }
        let conflicted = try await status(in: repository).changes.filter { $0.kind == .conflicted }.map(\.path)
        // A stop without conflicts is not one this pull can explain; the user decides what to do with it.
        guard !conflicted.isEmpty else { return }
        let abort = mode == .rebase ? ["rebase", "--abort"] : ["merge", "--abort"]
        let undo = try await git(abort, in: repository, accepting: [0, 1, 128])
        guard undo.succeeded else {
            log.error("git \(abort.joined(separator: " ")) after a stopped pull failed")
            return
        }
        throw GitError.updateConflicted(paths: conflicted)
    }

    package func revision(_ name: String, in repository: URL) async throws -> String? {
        // rev-parse takes `--end-of-options` only from git 2.30, older than some servers' git.
        guard !name.hasPrefix("-") else { return nil }
        let result = try await git(
            ["rev-parse", "--verify", "--quiet", name],
            in: repository,
            accepting: [0, 1]
        )
        return result.succeeded ? Self.trimmed(result) : nil
    }

    /// The commit a stopped rebase replays onto, from its state folder; `nil` when no rebase stopped.
    private func rebaseOnto(in repository: URL) async throws -> String? {
        for folder in ["rebase-merge", "rebase-apply"] {
            let file = try await gitPath("\(folder)/onto", in: repository).path(percentEncoded: false)
            if let data = FileManager.default.contents(atPath: file), let text = String(bytes: data, encoding: .utf8) {
                return text.trimming(.whitespacesAndNewlines)
            }
        }
        return nil
    }

    package func push(_ request: PushRequest, in repository: URL) async throws {
        try await runPush(Self.pushArguments(request), in: repository)
    }

    /// Runs a `git push --porcelain` and throws on the remote's refusal.
    func runPush(_ arguments: [String], in repository: URL) async throws {
        let result = try await remoteGit(arguments, in: repository, accepting: [0, 1])
        if let rejection = GitParser.pushRejection(result.stdoutText, errors: result.stderrText) {
            throw GitError.pushRejected(rejection)
        }
        guard result.succeeded else {
            throw GitError.commandFailed(
                command: "push",
                status: result.status,
                message: Self.firstLine(result.stderrText)
            )
        }
    }

    static func pushArguments(_ request: PushRequest) -> [String] {
        var arguments = ["push", "--porcelain"]
        if request.setUpstream { arguments.append("--set-upstream") }
        let destination = request.remoteBranch ?? request.branch
        if request.forceWithLease {
            // The lease alone expects whatever the last fetch saw, and background fetches run all the time:
            // `--force-if-includes` also wants that tip in the local branch's reflog, so commits fetched but
            // never seen locally are not overwritten. An expected SHA in the lease would switch that check off.
            arguments += ["--force-with-lease=refs/heads/\(destination)", "--force-if-includes"]
        }
        return arguments + [request.remote, "refs/heads/\(request.branch):refs/heads/\(destination)"]
    }
}
