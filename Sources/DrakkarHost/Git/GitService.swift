import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `git.*` group: each ``GitCall`` runs on the host's own git.
struct GitService: CallService {
    let git: CLIGitClient
    /// The indexes of the host's language servers, which go with a worktree removed here; `nil` for a host that runs
    /// none.
    var languageServerIndexes: LanguageServerIndexes?

    var group: String { "git" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(GitCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        // A change that reached git may have moved the repository even when it failed, as a conflict does.
        defer { if request.changesState { call.changed(.git, key: request.repository.path(percentEncoded: false)) } }
        do {
            return try await run(request, call)
        } catch let error as GitError {
            throw HostError.git(error)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func run(_ request: GitCall, _ call: HostCall) async throws -> CallReply {
        switch request {
        case .repositoryRoot(let folder):
            return .value(try await git.repositoryRoot(containing: folder))
        case .initRepository(let folder):
            try await git.initRepository(at: folder)
            return .value(Empty())
        case .hasCommits(let repository):
            return .value(try await git.hasCommits(in: repository))
        case .gitPath(let path, let repository):
            return .value(try await git.gitPath(path, in: repository))
        case .status(let repository):
            return .streamed(try await git.status(in: repository))
        case .diff(let target, let paths, let contextLines, let repository):
            return .streamed(try await git.diff(target, paths: paths, contextLines: contextLines, in: repository))
        case .numstat(let target, let paths, let repository):
            return .streamed(try await git.numstat(target, paths: paths, in: repository))
        case .changedFiles(let target, let repository):
            return .streamed(try await git.changedFiles(target, in: repository))
        case .mergeBase(let first, let second, let repository):
            return .value(try await git.mergeBase(first, second, in: repository))
        case .commitCount(let revisions, let repository):
            return .value(try await git.commitCount(revisions, in: repository))
        case .defaultBranch(let remote, let repository):
            return .value(try await git.defaultBranch(remote: remote, in: repository))
        case .log(let query, let repository):
            return .streamed(try await git.log(query, in: repository))
        case .refs(let repository):
            return .streamed(try await git.refs(in: repository))
        case .fileContents(let path, let revision, let repository):
            return .streamed(try await git.fileContents(path, at: revision, in: repository))
        case .fileContentsPrefix(let path, let revision, let limit, let repository):
            return .streamed(try await git.fileContents(path, at: revision, in: repository, readingAtMost: limit))
        case .checkoutContents(let path, let revision, let repository):
            return .streamed(try await git.checkoutContents(path, at: revision, in: repository))
        case .commit(let message, let paths, let amend, let repository):
            return .value(try await git.commit(message: message, paths: paths, amend: amend, in: repository))
        case .rollback(let paths, let revision, let deletingAdded, let repository):
            try await git.rollback(paths: paths, to: revision, deletingAdded: deletingAdded, in: repository)
            return .value(Empty())
        case .add(let paths, let repository):
            try await git.add(paths: paths, in: repository)
            return .value(Empty())
        case .stage(let upload, let path, let repository):
            try await git.stage(try await call.upload(upload, as: Data.self), at: path, in: repository)
            return .value(Empty())
        case .createBranch(let name, let startPoint, let checkout, let repository):
            try await git.createBranch(name, at: startPoint, checkout: checkout, in: repository)
            return .value(Empty())
        case .checkout(let branch, let track, let repository):
            try await git.checkout(branch, track: track, in: repository)
            return .value(Empty())
        case .deleteBranch(let name, let force, let repository):
            try await git.deleteBranch(name, force: force, in: repository)
            return .value(Empty())
        case .deleteBranchAtTip(let name, let tip, let repository):
            try await git.deleteBranch(name, at: tip, in: repository)
            return .value(Empty())
        case .renameBranch(let name, let newName, let repository):
            try await git.renameBranch(name, to: newName, in: repository)
            return .value(Empty())
        case .branchExists(let name, let repository):
            return .value(try await git.branchExists(name, in: repository))
        case .remoteBranchExists(let name, let remote, let repository):
            return .value(try await git.remoteBranchExists(name, remote: remote, in: repository))
        case .uniqueCommits(let branches, let repository):
            return .value(try await git.uniqueCommits(branches: branches, in: repository))
        case .mergedBranches(let repository):
            return .streamed(try await git.mergedBranches(in: repository))
        case .lostCommits(let refs, let repository):
            return .streamed(try await git.lostCommits(deleting: refs, in: repository))
        case .tracking(let name, let repository):
            return .value(try await git.tracking(of: name, in: repository))
        case .setTracking(let tracking, let name, let repository):
            try await git.setTracking(tracking, of: name, in: repository)
            return .value(Empty())
        case .reflogTips(let name, let repository):
            return .streamed(try await git.reflogTips(of: name, in: repository))
        case .renames(let name, let repository):
            return .streamed(try await git.renames(of: name, in: repository))
        case .headReflog(let depth, let repository):
            return .streamed(try await git.headReflog(depth: depth, in: repository))
        case .revision(let name, let repository):
            return .value(try await git.revision(name, in: repository))
        case .mergeFile(let current, let base, let other, let repository):
            return .streamed(try await git.mergeFile(current: current, base: base, other: other, in: repository))
        case .joinFile(let current, let base, let other, let labels, let repository):
            return .streamed(
                try await git.joinFile(current: current, base: base, other: other, labels: labels, in: repository)
            )
        case .fetch(let repository):
            try await git.fetch(in: repository)
            return .value(Empty())
        case .cloneWithoutCheckout(let url, let folder):
            try await git.cloneWithoutCheckout(url, into: folder)
            return .value(Empty())
        case .treeSize(let repository, let limit):
            return .value(try await git.treeSize(in: repository, stoppingPast: limit))
        case .checkoutHead(let repository):
            try await git.checkoutHead(in: repository)
            return .value(Empty())
        case .pull(let mode, let source, let repository):
            return .value(try await git.pull(mode, from: source, in: repository))
        case .update(let mode, let upstream, let repository):
            return .value(try await git.update(mode, onto: upstream, in: repository))
        case .push(let request, let repository):
            try await git.push(request, in: repository)
            return .value(Empty())
        case .deleteRemoteBranchAtTip(let name, let remote, let tip, let repository):
            try await git.deleteRemoteBranch(name, remote: remote, at: tip, in: repository)
            return .value(Empty())
        case .fetchRemoteBranch(let name, let remote, let repository):
            return .value(try await git.fetchRemoteBranch(name, remote: remote, in: repository))
        case .isAncestor(let commit, let revision, let repository):
            return .value(try await git.isAncestor(commit, of: revision, in: repository))
        case .remoteURL(let name, let repository):
            return .value(try await git.remoteURL(name: name, in: repository))
        case .checkMerge(let branch, let target, let repository):
            return .streamed(try await git.checkMerge(branch, into: target, in: repository))
        case .holdsPatches(let target, let revision, let repository):
            return .value(try await git.holdsPatches(target, of: revision, in: repository))
        case .merge(let branch, let name, let strategy, let uncommitted, let repository):
            return .streamed(
                try await git.merge(branch, named: name, strategy: strategy, uncommitted: uncommitted, in: repository)
            )
        case .mergeStashReason(let branch, let repository):
            return .streamed(try await git.mergeStashReason(branch, in: repository))
        case .mergeWithoutCheckout(let branch, let target, let tip, let strategy, let repository):
            return .streamed(
                try await git.mergeWithoutCheckout(branch, into: target, at: tip, strategy: strategy, in: repository)
            )
        case .restoreUncommitted(let stash, let repository):
            return .value(try await git.restoreUncommitted(stash, in: repository))
        case .undoMerge(let branch, let merged, let previous, let repository):
            return .streamed(try await git.undoMerge(into: branch, merged: merged, previous: previous, in: repository))
        case .operationInProgress(let repository, let status):
            return .streamed(try await git.operationInProgress(in: repository, status: status))
        case .changesSinceStop(let operation, let repository):
            return .streamed(try await git.changesSinceStop(operation, in: repository))
        case .abort(let operation, let repository):
            try await git.abort(operation, in: repository)
            return .value(Empty())
        case .continueOperation(let operation, let repository):
            return .streamed(try await git.continueOperation(operation, in: repository))
        case .skip(let operation, let repository):
            return .streamed(try await git.skip(operation, in: repository))
        case .startMerge(let target, let repository):
            return .streamed(try await git.startMerge(target, in: repository))
        case .startRebase(let target, let repository):
            return .streamed(try await git.startRebase(onto: target, in: repository))
        case .integrate(let mode, let target, let repository):
            return .streamed(try await git.integrate(mode, target, in: repository))
        case .cherryPick(let commit, let repository):
            return .streamed(try await git.cherryPick(commit, in: repository))
        case .unmergedFiles(let operation, let repository):
            return .streamed(try await git.unmergedFiles(of: operation, in: repository))
        case .accept(let side, let paths, let operation, let repository):
            try await git.accept(side, paths: paths, of: operation, in: repository)
            return .value(Empty())
        case .conflictDetails(let path, let operation, let repository):
            return .streamed(try await git.conflictDetails(path, of: operation, in: repository))
        case .resolveChoosing(let details, let choice, let operation, let repository):
            return .value(try await git.resolve(details, choosing: choice, of: operation, in: repository))
        case .workTreeContents(let path, let repository):
            return .streamed(await git.workTreeContents(path, in: repository))
        case .resolveWriting(let path, let upload, let operation, let repository):
            let resolution = try await call.upload(upload, as: GitResolution.self)
            try await git.resolve(
                path,
                with: resolution.contents,
                replacing: resolution.onDisk,
                of: operation,
                in: repository
            )
            return .value(Empty())
        case .worktrees(let repository):
            return .streamed(try await git.worktrees(in: repository))
        case .addWorktree(let path, let branch, let base, let repository):
            try await git.addWorktree(at: path, newBranch: branch, base: base, in: repository)
            return .value(Empty())
        case .removeWorktree(let path, let force, let repository):
            try await git.removeWorktree(at: path, force: force, in: repository)
            await languageServerIndexes?.removeIndexes(inside: path.path(percentEncoded: false))
            return .value(Empty())
        case .removeWorktreeAtHead(let path, let head, let repository):
            try await git.removeWorktree(at: path, ifHeadIs: head, in: repository)
            await languageServerIndexes?.removeIndexes(inside: path.path(percentEncoded: false))
            return .value(Empty())
        case .unlockWorktree(let path, let repository):
            try await git.unlockWorktree(at: path, in: repository)
            return .value(Empty())
        case .repairWorktree(let path, let repository):
            try await git.repairWorktree(at: path, in: repository)
            return .value(Empty())
        case .untrackedPaths(let patterns, let repository):
            return .streamed(try await git.untrackedPaths(matching: patterns, in: repository))
        case .ignoredPaths(let paths, let repository):
            return .streamed(try await git.ignoredPaths(paths, in: repository))
        case .trackedFilesUnder(let paths, let repository):
            return .streamed(try await git.trackedFiles(under: paths, in: repository))
        case .ignoreRule(let path, let repository):
            return .value(try await git.ignoreRule(of: path, in: repository))
        case .ignore(let path, let isFolder, let file, let repository):
            return .value(try await git.ignore(path, isFolder: isFolder, in: file, repository: repository))
        case .commonDir(let repository):
            return .value(try await git.commonDir(in: repository))
        case .worktreeTree(let repository):
            return .value(try await git.worktreeTree(in: repository))
        case .symbolicLinks(let paths, let revision, let repository):
            return .streamed(try await git.symbolicLinks(paths, at: revision, in: repository))
        case .mergeStashes(let repository):
            return .streamed(try await git.mergeStashes(in: repository))
        case .commitMessage(let commit, let repository):
            return .streamed(try await git.commitMessage(of: commit, in: repository))
        case .mergeChanges(let commit, let repository):
            return .streamed(try await git.mergeChanges(of: commit, in: repository))
        case .branchesContaining(let commit, let repository):
            return .streamed(try await git.branches(containing: commit, in: repository))
        case .userName(let repository):
            return .value(try await git.userName(in: repository))
        case .userEmail(let repository):
            return .value(try await git.userEmail(in: repository))
        case .trackedFiles(let repository):
            return .streamed(try await git.trackedFiles(in: repository))
        case .numstatBetween(let base, let tip, let repository):
            return .streamed(try await git.numstat(from: base, to: tip, in: repository))
        case .unpushedChangedFiles(let tip, let repository):
            return .streamed(try await git.unpushedChangedFiles(of: tip, in: repository))
        case .unpushedCommits(let tip, let repository):
            return .streamed(try await git.unpushedCommits(of: tip, in: repository))
        case .changedFilesOfCommits(let commits, let repository):
            return .streamed(try await git.changedFiles(ofCommits: commits, in: repository))
        case .changedFilesOverSpans(let spans, let repository):
            return .streamed(try await git.changedFiles(over: spans, in: repository))
        case .upstream(let branch, let repository):
            return .value(try await git.upstream(of: branch, in: repository))
        case .remotes(let repository):
            return .value(try await git.remotes(in: repository))
        case .pushRemote(let branch, let repository):
            return .value(try await git.pushRemote(of: branch, in: repository))
        case .pushDefault(let repository):
            return .value(try await git.pushDefault(in: repository))
        case .createdFrom(let branch, let repository):
            return .value(try await git.createdFrom(branch, in: repository))
        }
    }
}
