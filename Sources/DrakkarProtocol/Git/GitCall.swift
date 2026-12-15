import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `git.*` group: one per operation of ``GitClient`` and ``GitDetails``, run by the host in
/// the working copy `repository` names.
///
/// The method is `git.<case>`; its params are the call itself. Paths are the host's.
package enum GitCall: Codable, Hashable, Sendable {
    case repositoryRoot(folder: URL)
    case initRepository(folder: URL)
    case hasCommits(repository: URL)
    case gitPath(path: String, repository: URL)
    case status(repository: URL)
    case diff(target: DiffTarget, paths: [String], contextLines: Int, repository: URL)
    case numstat(target: DiffTarget, paths: [String], repository: URL)
    case changedFiles(target: DiffTarget, repository: URL)
    case mergeBase(first: String, second: String, repository: URL)
    case commitCount(revisions: String, repository: URL)
    case defaultBranch(remote: String, repository: URL)
    case log(query: LogQuery, repository: URL)
    case refs(repository: URL)
    case fileContents(path: String, revision: Revision, repository: URL)
    case fileContentsPrefix(path: String, revision: Revision, limit: Int, repository: URL)
    case checkoutContents(path: String, revision: Revision, repository: URL)
    case commit(message: String, paths: [String], amend: Bool, repository: URL)
    case rollback(paths: [String], revision: String, deletingAdded: Bool, repository: URL)
    case add(paths: [String], repository: URL)
    case stage(upload: UInt32, path: String, repository: URL)
    case createBranch(name: String, startPoint: String?, checkout: Bool, repository: URL)
    case checkout(branch: String, track: Bool, repository: URL)
    case deleteBranch(name: String, force: Bool, repository: URL)
    case deleteBranchAtTip(name: String, tip: String, repository: URL)
    case renameBranch(name: String, newName: String, repository: URL)
    case branchExists(name: String, repository: URL)
    case remoteBranchExists(name: String, remote: String, repository: URL)
    case uniqueCommits(branches: [String], repository: URL)
    case mergedBranches(repository: URL)
    case lostCommits(refs: [String], repository: URL)
    case tracking(name: String, repository: URL)
    case setTracking(tracking: BranchTracking, name: String, repository: URL)
    case reflogTips(name: String, repository: URL)
    case renames(name: String, repository: URL)
    case headReflog(depth: Int, repository: URL)
    case revision(name: String, repository: URL)
    case mergeFile(current: URL, base: URL, other: URL, repository: URL)
    case joinFile(current: URL, base: URL, other: URL, labels: [String], repository: URL)
    case fetch(repository: URL)
    case cloneWithoutCheckout(url: String, folder: URL)
    case treeSize(repository: URL, limit: GitTreeSize)
    case checkoutHead(repository: URL)
    case pull(mode: PullMode, source: UpstreamRef?, repository: URL)
    case update(mode: PullMode, upstream: String, repository: URL)
    case push(request: PushRequest, repository: URL)
    case deleteRemoteBranchAtTip(name: String, remote: String, tip: String, repository: URL)
    case fetchRemoteBranch(name: String, remote: String, repository: URL)
    case isAncestor(commit: String, revision: String, repository: URL)
    case remoteURL(name: String, repository: URL)
    case checkMerge(branch: String, target: String, repository: URL)
    case holdsPatches(target: String, revision: String, repository: URL)
    case merge(branch: String, name: String, strategy: MergeStrategy, uncommitted: MergeUncommitted, repository: URL)
    case mergeStashReason(branch: String, repository: URL)
    case mergeWithoutCheckout(branch: String, target: String, tip: String, strategy: MergeStrategy, repository: URL)
    case restoreUncommitted(stash: String, repository: URL)
    case undoMerge(branch: String, merged: String, previous: String, repository: URL)
    case operationInProgress(repository: URL, status: StatusSnapshot?)
    case changesSinceStop(operation: GitOperation, repository: URL)
    case abort(operation: GitOperation, repository: URL)
    case continueOperation(operation: GitOperation, repository: URL)
    case skip(operation: GitOperation, repository: URL)
    case startMerge(target: String, repository: URL)
    case startRebase(target: String, repository: URL)
    case integrate(mode: PullMode, target: String, repository: URL)
    case cherryPick(commit: String, repository: URL)
    case unmergedFiles(operation: GitOperation, repository: URL)
    case accept(side: ConflictSide, paths: [String], operation: GitOperation, repository: URL)
    case conflictDetails(path: String, operation: GitOperation, repository: URL)
    case resolveChoosing(details: ConflictDetails, choice: ConflictChoice, operation: GitOperation, repository: URL)
    case workTreeContents(path: String, repository: URL)
    case resolveWriting(path: String, upload: UInt32, operation: GitOperation, repository: URL)
    case worktrees(repository: URL)
    case addWorktree(path: URL, branch: String, base: String, repository: URL)
    case removeWorktree(path: URL, force: WorktreeRemovalForce, repository: URL)
    case removeWorktreeAtHead(path: URL, head: String, repository: URL)
    case unlockWorktree(path: URL, repository: URL)
    case repairWorktree(path: URL, repository: URL)
    case commonDir(repository: URL)
    case untrackedPaths(patterns: [String], repository: URL)
    case ignoredPaths(paths: [String], repository: URL)
    case trackedFilesUnder(paths: [String], repository: URL)
    case ignoreRule(path: String, repository: URL)
    case ignore(path: String, isFolder: Bool, file: IgnoreFile, repository: URL)
    case worktreeTree(repository: URL)
    case symbolicLinks(paths: [String], revision: String, repository: URL)
    case mergeStashes(repository: URL)
    case commitMessage(commit: String, repository: URL)
    case mergeChanges(commit: String, repository: URL)
    case branchesContaining(commit: String, repository: URL)
    case userName(repository: URL)
    case userEmail(repository: URL)
    case trackedFiles(repository: URL)
    case numstatBetween(base: String, tip: String, repository: URL)
    case unpushedChangedFiles(tip: String, repository: URL)
    case unpushedCommits(tip: String, repository: URL)
    case changedFilesOfCommits(commits: [String], repository: URL)
    case changedFilesOverSpans(spans: [CommitSpan: [String]], repository: URL)
    case upstream(branch: String, repository: URL)
    case remotes(repository: URL)
    case pushRemote(branch: String, repository: URL)
    case pushDefault(repository: URL)
    case createdFrom(branch: String, repository: URL)

    /// The method's name: `git.` and the case.
    package var method: String {
        switch self {
        case .repositoryRoot: "git.repositoryRoot"
        case .initRepository: "git.initRepository"
        case .hasCommits: "git.hasCommits"
        case .gitPath: "git.gitPath"
        case .status: "git.status"
        case .diff: "git.diff"
        case .numstat: "git.numstat"
        case .changedFiles: "git.changedFiles"
        case .mergeBase: "git.mergeBase"
        case .commitCount: "git.commitCount"
        case .defaultBranch: "git.defaultBranch"
        case .log: "git.log"
        case .refs: "git.refs"
        case .fileContents: "git.fileContents"
        case .fileContentsPrefix: "git.fileContentsPrefix"
        case .checkoutContents: "git.checkoutContents"
        case .commit: "git.commit"
        case .rollback: "git.rollback"
        case .add: "git.add"
        case .stage: "git.stage"
        case .createBranch: "git.createBranch"
        case .checkout: "git.checkout"
        case .deleteBranch: "git.deleteBranch"
        case .deleteBranchAtTip: "git.deleteBranchAtTip"
        case .renameBranch: "git.renameBranch"
        case .branchExists: "git.branchExists"
        case .remoteBranchExists: "git.remoteBranchExists"
        case .uniqueCommits: "git.uniqueCommits"
        case .mergedBranches: "git.mergedBranches"
        case .lostCommits: "git.lostCommits"
        case .tracking: "git.tracking"
        case .setTracking: "git.setTracking"
        case .reflogTips: "git.reflogTips"
        case .renames: "git.renames"
        case .headReflog: "git.headReflog"
        case .revision: "git.revision"
        case .mergeFile: "git.mergeFile"
        case .joinFile: "git.joinFile"
        case .fetch: "git.fetch"
        case .cloneWithoutCheckout: "git.cloneWithoutCheckout"
        case .treeSize: "git.treeSize"
        case .checkoutHead: "git.checkoutHead"
        case .pull: "git.pull"
        case .update: "git.update"
        case .push: "git.push"
        case .deleteRemoteBranchAtTip: "git.deleteRemoteBranchAtTip"
        case .fetchRemoteBranch: "git.fetchRemoteBranch"
        case .isAncestor: "git.isAncestor"
        case .remoteURL: "git.remoteURL"
        case .checkMerge: "git.checkMerge"
        case .holdsPatches: "git.holdsPatches"
        case .merge: "git.merge"
        case .mergeStashReason: "git.mergeStashReason"
        case .mergeWithoutCheckout: "git.mergeWithoutCheckout"
        case .restoreUncommitted: "git.restoreUncommitted"
        case .undoMerge: "git.undoMerge"
        case .operationInProgress: "git.operationInProgress"
        case .changesSinceStop: "git.changesSinceStop"
        case .abort: "git.abort"
        case .continueOperation: "git.continueOperation"
        case .skip: "git.skip"
        case .startMerge: "git.startMerge"
        case .startRebase: "git.startRebase"
        case .integrate: "git.integrate"
        case .cherryPick: "git.cherryPick"
        case .unmergedFiles: "git.unmergedFiles"
        case .accept: "git.accept"
        case .conflictDetails: "git.conflictDetails"
        case .resolveChoosing: "git.resolveChoosing"
        case .workTreeContents: "git.workTreeContents"
        case .resolveWriting: "git.resolveWriting"
        case .worktrees: "git.worktrees"
        case .addWorktree: "git.addWorktree"
        case .removeWorktree: "git.removeWorktree"
        case .removeWorktreeAtHead: "git.removeWorktreeAtHead"
        case .unlockWorktree: "git.unlockWorktree"
        case .repairWorktree: "git.repairWorktree"
        case .commonDir: "git.commonDir"
        case .untrackedPaths: "git.untrackedPaths"
        case .ignoredPaths: "git.ignoredPaths"
        case .trackedFilesUnder: "git.trackedFilesUnder"
        case .ignoreRule: "git.ignoreRule"
        case .ignore: "git.ignore"
        case .worktreeTree: "git.worktreeTree"
        case .symbolicLinks: "git.symbolicLinks"
        case .mergeStashes: "git.mergeStashes"
        case .commitMessage: "git.commitMessage"
        case .mergeChanges: "git.mergeChanges"
        case .branchesContaining: "git.branchesContaining"
        case .userName: "git.userName"
        case .userEmail: "git.userEmail"
        case .trackedFiles: "git.trackedFiles"
        case .numstatBetween: "git.numstatBetween"
        case .unpushedChangedFiles: "git.unpushedChangedFiles"
        case .unpushedCommits: "git.unpushedCommits"
        case .changedFilesOfCommits: "git.changedFilesOfCommits"
        case .changedFilesOverSpans: "git.changedFilesOverSpans"
        case .upstream: "git.upstream"
        case .remotes: "git.remotes"
        case .pushRemote: "git.pushRemote"
        case .pushDefault: "git.pushDefault"
        case .createdFrom: "git.createdFrom"
        }
    }

    /// The working copy the call runs in: its `repository`, or the `folder` of a call that makes one.
    package var repository: URL {  // swiftlint:disable:this function_body_length
        switch self {
        case .repositoryRoot(let url): url
        case .initRepository(let url): url
        case .hasCommits(let url): url
        case .gitPath(_, let url): url
        case .status(let url): url
        case .diff(_, _, _, let url): url
        case .numstat(_, _, let url): url
        case .changedFiles(_, let url): url
        case .mergeBase(_, _, let url): url
        case .commitCount(_, let url): url
        case .defaultBranch(_, let url): url
        case .log(_, let url): url
        case .refs(let url): url
        case .fileContents(_, _, let url): url
        case .fileContentsPrefix(_, _, _, let url): url
        case .checkoutContents(_, _, let url): url
        case .commit(_, _, _, let url): url
        case .rollback(_, _, _, let url): url
        case .add(_, let url): url
        case .stage(_, _, let url): url
        case .createBranch(_, _, _, let url): url
        case .checkout(_, _, let url): url
        case .deleteBranch(_, _, let url): url
        case .deleteBranchAtTip(_, _, let url): url
        case .renameBranch(_, _, let url): url
        case .branchExists(_, let url): url
        case .remoteBranchExists(_, _, let url): url
        case .uniqueCommits(_, let url): url
        case .mergedBranches(let url): url
        case .lostCommits(_, let url): url
        case .tracking(_, let url): url
        case .setTracking(_, _, let url): url
        case .reflogTips(_, let url): url
        case .renames(_, let url): url
        case .headReflog(_, let url): url
        case .revision(_, let url): url
        case .mergeFile(_, _, _, let url): url
        case .joinFile(_, _, _, _, let url): url
        case .fetch(let url): url
        case .cloneWithoutCheckout(_, let url): url
        case .treeSize(let url, _): url
        case .checkoutHead(let url): url
        case .pull(_, _, let url): url
        case .update(_, _, let url): url
        case .push(_, let url): url
        case .deleteRemoteBranchAtTip(_, _, _, let url): url
        case .fetchRemoteBranch(_, _, let url): url
        case .isAncestor(_, _, let url): url
        case .remoteURL(_, let url): url
        case .checkMerge(_, _, let url): url
        case .holdsPatches(_, _, let url): url
        case .merge(_, _, _, _, let url): url
        case .mergeStashReason(_, let url): url
        case .mergeWithoutCheckout(_, _, _, _, let url): url
        case .restoreUncommitted(_, let url): url
        case .undoMerge(_, _, _, let url): url
        case .operationInProgress(let url, _): url
        case .changesSinceStop(_, let url): url
        case .abort(_, let url): url
        case .continueOperation(_, let url): url
        case .skip(_, let url): url
        case .startMerge(_, let url): url
        case .startRebase(_, let url): url
        case .integrate(_, _, let url): url
        case .cherryPick(_, let url): url
        case .unmergedFiles(_, let url): url
        case .accept(_, _, _, let url): url
        case .conflictDetails(_, _, let url): url
        case .resolveChoosing(_, _, _, let url): url
        case .workTreeContents(_, let url): url
        case .resolveWriting(_, _, _, let url): url
        case .worktrees(let url): url
        case .addWorktree(_, _, _, let url): url
        case .removeWorktree(_, _, let url): url
        case .removeWorktreeAtHead(_, _, let url): url
        case .unlockWorktree(_, let url): url
        case .repairWorktree(_, let url): url
        case .commonDir(let url): url
        case .untrackedPaths(_, let url): url
        case .ignoredPaths(_, let url): url
        case .trackedFilesUnder(_, let url): url
        case .ignoreRule(_, let url): url
        case .ignore(_, _, _, let url): url
        case .worktreeTree(let url): url
        case .symbolicLinks(_, _, let url): url
        case .mergeStashes(let url): url
        case .commitMessage(_, let url): url
        case .mergeChanges(_, let url): url
        case .branchesContaining(_, let url): url
        case .userName(let url), .userEmail(let url): url
        case .trackedFiles(let url): url
        case .numstatBetween(_, _, let url): url
        case .unpushedChangedFiles(_, let url): url
        case .unpushedCommits(_, let url): url
        case .changedFilesOfCommits(_, let url): url
        case .changedFilesOverSpans(_, let url): url
        case .upstream(_, let url): url
        case .remotes(let url): url
        case .pushRemote(_, let url): url
        case .pushDefault(let url): url
        case .createdFrom(_, let url): url
        }
    }

    /// Whether the call changes the repository: it carries a `requestKey`, and the host runs it once.
    package var changesState: Bool {
        switch self {
        case .initRepository, .commit, .rollback, .add, .stage, .createBranch, .checkout, .deleteBranch,
            .deleteBranchAtTip, .renameBranch, .setTracking, .fetch, .cloneWithoutCheckout, .checkoutHead, .pull,
            .update, .push, .deleteRemoteBranchAtTip, .fetchRemoteBranch, .merge,
            .mergeWithoutCheckout, .restoreUncommitted, .undoMerge, .abort, .continueOperation, .skip, .startMerge,
            .startRebase, .integrate, .cherryPick, .accept, .resolveChoosing, .resolveWriting, .addWorktree,
            .removeWorktree, .removeWorktreeAtHead,
            .unlockWorktree, .repairWorktree, .ignore:
            true
        case .repositoryRoot, .hasCommits, .gitPath, .status, .diff, .numstat, .changedFiles, .mergeBase,
            .commitCount, .defaultBranch, .log, .refs, .fileContents, .fileContentsPrefix, .checkoutContents,
            .branchExists,
            .remoteBranchExists, .uniqueCommits, .mergedBranches, .lostCommits, .tracking, .reflogTips, .renames,
            .headReflog, .revision, .mergeFile, .joinFile, .treeSize, .isAncestor, .remoteURL, .checkMerge,
            .holdsPatches, .mergeStashReason, .operationInProgress, .changesSinceStop, .unmergedFiles,
            .conflictDetails, .workTreeContents, .worktrees, .commonDir, .worktreeTree, .symbolicLinks,
            .mergeStashes, .commitMessage, .mergeChanges, .branchesContaining, .userName, .userEmail, .trackedFiles,
            .numstatBetween,
            .unpushedChangedFiles, .unpushedCommits, .changedFilesOfCommits, .changedFilesOverSpans, .upstream,
            .remotes, .pushRemote, .pushDefault, .createdFrom, .untrackedPaths, .ignoredPaths, .trackedFilesUnder,
            .ignoreRule:
            false
        }
    }

    /// Whether the answer comes on a stream rather than in the RPC answer: it can outgrow an RPC frame.
    package var streamsAnswer: Bool {
        switch self {
        case .status, .diff, .numstat, .changedFiles, .log, .refs, .fileContents, .fileContentsPrefix,
            .checkoutContents,
            .mergedBranches, .lostCommits, .reflogTips, .renames, .headReflog, .mergeFile, .joinFile, .checkMerge,
            .mergeStashReason, .operationInProgress, .changesSinceStop, .unmergedFiles, .conflictDetails,
            .workTreeContents, .worktrees, .symbolicLinks, .mergeStashes, .commitMessage, .mergeChanges,
            .branchesContaining,
            .trackedFiles, .numstatBetween, .unpushedChangedFiles, .unpushedCommits, .changedFilesOfCommits,
            .changedFilesOverSpans, .merge, .mergeWithoutCheckout, .undoMerge, .continueOperation, .skip,
            .startMerge, .startRebase, .integrate, .cherryPick, .untrackedPaths, .ignoredPaths, .trackedFilesUnder:
            true
        case .repositoryRoot, .initRepository, .hasCommits, .gitPath, .mergeBase, .commitCount, .defaultBranch,
            .commit, .rollback, .add, .stage, .createBranch, .checkout, .deleteBranch, .deleteBranchAtTip,
            .renameBranch, .branchExists, .remoteBranchExists, .uniqueCommits, .tracking, .setTracking, .revision,
            .fetch, .cloneWithoutCheckout, .treeSize, .checkoutHead, .pull, .update, .push, .deleteRemoteBranchAtTip,
            .fetchRemoteBranch, .isAncestor, .remoteURL, .holdsPatches,
            .restoreUncommitted, .abort, .accept, .resolveChoosing, .resolveWriting, .addWorktree, .removeWorktree,
            .removeWorktreeAtHead, .unlockWorktree, .repairWorktree, .commonDir, .worktreeTree, .userName, .userEmail,
            .upstream, .remotes, .pushRemote, .pushDefault, .createdFrom, .ignoreRule, .ignore:
            false
        }
    }
}

/// What a resolution written over a conflicted file uploads: the bytes it writes and those it was made
/// against.
package struct GitResolution: Codable, Hashable, Sendable {
    package var contents: Data
    package var onDisk: Data?

    package init(contents: Data, onDisk: Data?) {
        self.contents = contents
        self.onDisk = onDisk
    }
}
