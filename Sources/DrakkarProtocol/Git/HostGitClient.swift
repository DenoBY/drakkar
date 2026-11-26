import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``GitClient`` and ``GitDetails`` of a machine: every operation is a `git.*` call its host runs.
///
/// Errors come back as the host threw them: `GitError` as is, a cancelled call as `CancellationError`;
/// anything else is the call's `HostError`, such as `offline`.
package struct HostGitClient: GitClient, GitDetails {
    private let client: HostClient

    /// Reaches the machine through `client`.
    package init(client: HostClient) {
        self.client = client
    }

    package func repositoryRoot(containing folder: URL) async throws -> URL? {
        try await perform(.repositoryRoot(folder: folder), as: URL?.self)
    }

    package func initRepository(at folder: URL) async throws {
        _ = try await perform(.initRepository(folder: folder), as: Empty.self)
    }

    package func hasCommits(in repository: URL) async throws -> Bool {
        try await perform(.hasCommits(repository: repository), as: Bool.self)
    }

    package func gitPath(_ path: String, in repository: URL) async throws -> URL {
        try await perform(.gitPath(path: path, repository: repository), as: URL.self)
    }

    package func status(in repository: URL) async throws -> StatusSnapshot {
        try await perform(.status(repository: repository), as: StatusSnapshot.self)
    }

    package func diff(_ target: DiffTarget, paths: [String], contextLines: Int, in repository: URL) async throws
        -> [FileDiff]
    {
        try await perform(
            .diff(target: target, paths: paths, contextLines: contextLines, repository: repository),
            as: [FileDiff].self
        )
    }

    package func numstat(_ target: DiffTarget, paths: [String], in repository: URL) async throws -> [DiffStat] {
        try await perform(.numstat(target: target, paths: paths, repository: repository), as: [DiffStat].self)
    }

    package func changedFiles(_ target: DiffTarget, in repository: URL) async throws -> [FileChange] {
        try await perform(.changedFiles(target: target, repository: repository), as: [FileChange].self)
    }

    package func mergeBase(_ first: String, _ second: String, in repository: URL) async throws -> String? {
        try await perform(.mergeBase(first: first, second: second, repository: repository), as: String?.self)
    }

    package func commitCount(_ revisions: String, in repository: URL) async throws -> Int {
        try await perform(.commitCount(revisions: revisions, repository: repository), as: Int.self)
    }

    package func defaultBranch(remote: String, in repository: URL) async throws -> String? {
        try await perform(.defaultBranch(remote: remote, repository: repository), as: String?.self)
    }

    package func log(_ query: LogQuery, in repository: URL) async throws -> [Commit] {
        try await perform(.log(query: query, repository: repository), as: [Commit].self)
    }

    package func refs(in repository: URL) async throws -> [BranchRef] {
        try await perform(.refs(repository: repository), as: [BranchRef].self)
    }

    package func fileContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        try await perform(.fileContents(path: path, revision: revision, repository: repository), as: Data?.self)
    }

    package func fileContents(_ path: String, at revision: Revision, in repository: URL, readingAtMost limit: Int)
        async throws -> Data?
    {
        try await perform(
            .fileContentsPrefix(path: path, revision: revision, limit: limit, repository: repository),
            as: Data?.self
        )
    }

    package func checkoutContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        try await perform(.checkoutContents(path: path, revision: revision, repository: repository), as: Data?.self)
    }

    package func commit(message: String, paths: [String], amend: Bool, in repository: URL) async throws -> String {
        try await perform(
            .commit(message: message, paths: paths, amend: amend, repository: repository),
            as: String.self
        )
    }

    package func rollback(paths: [String], to revision: String, deletingAdded: Bool, in repository: URL) async throws {
        _ = try await perform(
            .rollback(paths: paths, revision: revision, deletingAdded: deletingAdded, repository: repository),
            as: Empty.self
        )
    }

    package func add(paths: [String], in repository: URL) async throws {
        _ = try await perform(.add(paths: paths, repository: repository), as: Empty.self)
    }

    package func stage(_ contents: Data, at path: String, in repository: URL) async throws {
        _ = try await perform(uploading: contents, as: Empty.self) {
            .stage(upload: $0, path: path, repository: repository)
        }
    }

    package func createBranch(_ name: String, at startPoint: String?, checkout: Bool, in repository: URL) async throws {
        _ = try await perform(
            .createBranch(name: name, startPoint: startPoint, checkout: checkout, repository: repository),
            as: Empty.self
        )
    }

    package func checkout(_ branch: String, track: Bool, in repository: URL) async throws {
        _ = try await perform(.checkout(branch: branch, track: track, repository: repository), as: Empty.self)
    }

    package func deleteBranch(_ name: String, force: Bool, in repository: URL) async throws {
        _ = try await perform(.deleteBranch(name: name, force: force, repository: repository), as: Empty.self)
    }

    package func deleteBranch(_ name: String, at tip: String, in repository: URL) async throws {
        _ = try await perform(.deleteBranchAtTip(name: name, tip: tip, repository: repository), as: Empty.self)
    }

    package func renameBranch(_ name: String, to newName: String, in repository: URL) async throws {
        _ = try await perform(.renameBranch(name: name, newName: newName, repository: repository), as: Empty.self)
    }

    package func branchExists(_ name: String, in repository: URL) async throws -> Bool {
        try await perform(.branchExists(name: name, repository: repository), as: Bool.self)
    }

    package func remoteBranchExists(_ name: String, remote: String, in repository: URL) async throws -> Bool {
        try await perform(.remoteBranchExists(name: name, remote: remote, repository: repository), as: Bool.self)
    }

    package func uniqueCommits(branches: [String], in repository: URL) async throws -> Int {
        try await perform(.uniqueCommits(branches: branches, repository: repository), as: Int.self)
    }

    package func mergedBranches(in repository: URL) async throws -> MergedBranches {
        try await perform(.mergedBranches(repository: repository), as: MergedBranches.self)
    }

    package func lostCommits(deleting refs: [String], in repository: URL) async throws -> [String: Int] {
        try await perform(.lostCommits(refs: refs, repository: repository), as: [String: Int].self)
    }

    package func tracking(of name: String, in repository: URL) async throws -> BranchTracking? {
        try await perform(.tracking(name: name, repository: repository), as: BranchTracking?.self)
    }

    package func setTracking(_ tracking: BranchTracking, of name: String, in repository: URL) async throws {
        _ = try await perform(.setTracking(tracking: tracking, name: name, repository: repository), as: Empty.self)
    }

    package func reflogTips(of name: String, in repository: URL) async throws -> [String] {
        try await perform(.reflogTips(name: name, repository: repository), as: [String].self)
    }

    package func renames(of name: String, in repository: URL) async throws -> [BranchRename] {
        try await perform(.renames(name: name, repository: repository), as: [BranchRename].self)
    }

    package func headReflog(depth: Int, in repository: URL) async throws -> [ReflogEntry] {
        try await perform(.headReflog(depth: depth, repository: repository), as: [ReflogEntry].self)
    }

    package func revision(_ name: String, in repository: URL) async throws -> String? {
        try await perform(.revision(name: name, repository: repository), as: String?.self)
    }

    package func mergeFile(current: URL, base: URL, other: URL, in repository: URL) async throws -> Data? {
        try await perform(
            .mergeFile(current: current, base: base, other: other, repository: repository),
            as: Data?.self
        )
    }

    package func joinFile(current: URL, base: URL, other: URL, labels: [String], in repository: URL) async throws
        -> Data
    {
        try await perform(
            .joinFile(current: current, base: base, other: other, labels: labels, repository: repository),
            as: Data.self
        )
    }

    package func fetch(in repository: URL) async throws {
        _ = try await perform(.fetch(repository: repository), as: Empty.self)
    }

    package func cloneWithoutCheckout(_ url: String, into folder: URL) async throws {
        _ = try await perform(.cloneWithoutCheckout(url: url, folder: folder), as: Empty.self)
    }

    package func treeSize(in repository: URL, stoppingPast limit: GitTreeSize) async throws -> GitTreeSize {
        try await perform(.treeSize(repository: repository, limit: limit), as: GitTreeSize.self)
    }

    package func checkoutHead(in repository: URL) async throws {
        _ = try await perform(.checkoutHead(repository: repository), as: Empty.self)
    }

    package func pull(_ mode: PullMode, from source: UpstreamRef?, in repository: URL) async throws
        -> UncommittedRestore
    {
        try await perform(.pull(mode: mode, source: source, repository: repository), as: UncommittedRestore.self)
    }

    package func update(_ mode: PullMode, onto upstream: String, in repository: URL) async throws
        -> UncommittedRestore
    {
        try await perform(
            .update(mode: mode, upstream: upstream, repository: repository),
            as: UncommittedRestore.self
        )
    }

    package func push(_ request: PushRequest, in repository: URL) async throws {
        _ = try await perform(.push(request: request, repository: repository), as: Empty.self)
    }

    package func deleteRemoteBranch(_ name: String, remote: String, in repository: URL) async throws {
        _ = try await perform(.deleteRemoteBranch(name: name, remote: remote, repository: repository), as: Empty.self)
    }

    package func deleteRemoteBranch(_ name: String, remote: String, at tip: String, in repository: URL) async throws {
        _ = try await perform(
            .deleteRemoteBranchAtTip(name: name, remote: remote, tip: tip, repository: repository),
            as: Empty.self
        )
    }

    package func fetchRemoteBranch(_ name: String, remote: String, in repository: URL) async throws -> String? {
        try await perform(.fetchRemoteBranch(name: name, remote: remote, repository: repository), as: String?.self)
    }

    package func isAncestor(_ commit: String, of revision: String, in repository: URL) async throws -> Bool {
        try await perform(.isAncestor(commit: commit, revision: revision, repository: repository), as: Bool.self)
    }

    package func remoteURL(name: String, in repository: URL) async throws -> String? {
        try await perform(.remoteURL(name: name, repository: repository), as: String?.self)
    }

    package func checkMerge(_ branch: String, into target: String, in repository: URL) async throws -> MergeTreeResult {
        try await perform(.checkMerge(branch: branch, target: target, repository: repository), as: MergeTreeResult.self)
    }

    package func holdsPatches(_ target: String, of revision: String, in repository: URL) async throws -> Bool {
        try await perform(.holdsPatches(target: target, revision: revision, repository: repository), as: Bool.self)
    }

    package func merge(
        _ branch: String,
        named name: String,
        strategy: MergeStrategy,
        uncommitted: MergeUncommitted,
        in repository: URL
    ) async throws -> MergeOutcome {
        try await perform(
            .merge(branch: branch, name: name, strategy: strategy, uncommitted: uncommitted, repository: repository),
            as: MergeOutcome.self
        )
    }

    package func mergeStashReason(_ branch: String, in repository: URL) async throws -> MergeStashReason? {
        try await perform(.mergeStashReason(branch: branch, repository: repository), as: MergeStashReason?.self)
    }

    package func mergeWithoutCheckout(
        _ branch: String,
        into target: String,
        at tip: String,
        strategy: MergeStrategy,
        in repository: URL
    ) async throws -> MergeOutcome {
        try await perform(
            .mergeWithoutCheckout(branch: branch, target: target, tip: tip, strategy: strategy, repository: repository),
            as: MergeOutcome.self
        )
    }

    package func restoreUncommitted(_ stash: String, in repository: URL) async throws -> UncommittedRestore {
        try await perform(.restoreUncommitted(stash: stash, repository: repository), as: UncommittedRestore.self)
    }

    package func undoMerge(into branch: String, merged: String, previous: String, in repository: URL) async throws
        -> MergeUndo
    {
        try await perform(
            .undoMerge(branch: branch, merged: merged, previous: previous, repository: repository),
            as: MergeUndo.self
        )
    }

    package func operationInProgress(in repository: URL, status: StatusSnapshot?) async throws -> GitOperation? {
        // The host reads only the branch and the unmerged entries of a status it is given: the rest stays here.
        var needed = status
        needed?.changes = []
        needed?.ignored = []
        return try await perform(.operationInProgress(repository: repository, status: needed), as: GitOperation?.self)
    }

    package func changesSinceStop(_ operation: GitOperation, in repository: URL) async throws -> [String] {
        try await perform(.changesSinceStop(operation: operation, repository: repository), as: [String].self)
    }

    package func abort(_ operation: GitOperation, in repository: URL) async throws {
        _ = try await perform(.abort(operation: operation, repository: repository), as: Empty.self)
    }

    package func continueOperation(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? {
        try await perform(.continueOperation(operation: operation, repository: repository), as: GitOperation?.self)
    }

    package func skip(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? {
        try await perform(.skip(operation: operation, repository: repository), as: GitOperation?.self)
    }

    package func startMerge(_ target: String, in repository: URL) async throws -> OperationStart {
        try await perform(.startMerge(target: target, repository: repository), as: OperationStart.self)
    }

    package func startRebase(onto target: String, in repository: URL) async throws -> OperationStart {
        try await perform(.startRebase(target: target, repository: repository), as: OperationStart.self)
    }

    package func integrate(_ mode: PullMode, _ target: String, in repository: URL) async throws
        -> IntegrationOutcome
    {
        try await perform(.integrate(mode: mode, target: target, repository: repository), as: IntegrationOutcome.self)
    }

    package func cherryPick(_ commit: String, in repository: URL) async throws -> CherryPickOutcome {
        try await perform(.cherryPick(commit: commit, repository: repository), as: CherryPickOutcome.self)
    }

    package func unmergedFiles(of operation: GitOperation, in repository: URL) async throws -> [UnmergedFile] {
        try await perform(.unmergedFiles(operation: operation, repository: repository), as: [UnmergedFile].self)
    }

    package func accept(_ side: ConflictSide, paths: [String], of operation: GitOperation, in repository: URL)
        async throws
    {
        _ = try await perform(
            .accept(side: side, paths: paths, operation: operation, repository: repository),
            as: Empty.self
        )
    }

    package func conflictDetails(_ path: String, of operation: GitOperation, in repository: URL) async throws
        -> ConflictDetails?
    {
        try await perform(
            .conflictDetails(path: path, operation: operation, repository: repository),
            as: ConflictDetails?.self
        )
    }

    @discardableResult
    package func resolve(
        _ details: ConflictDetails,
        choosing choice: ConflictChoice,
        of operation: GitOperation,
        in repository: URL
    ) async throws -> ConflictChoiceOutcome {
        try await perform(
            .resolveChoosing(details: details, choice: choice, operation: operation, repository: repository),
            as: ConflictChoiceOutcome.self
        )
    }

    package func workTreeContents(_ path: String, in repository: URL) async -> Data? {
        (try? await perform(.workTreeContents(path: path, repository: repository), as: Data?.self)) ?? nil
    }

    package func resolve(
        _ path: String,
        with contents: Data,
        replacing onDisk: Data?,
        of operation: GitOperation,
        in repository: URL
    ) async throws {
        _ = try await perform(uploading: GitResolution(contents: contents, onDisk: onDisk), as: Empty.self) {
            .resolveWriting(path: path, upload: $0, operation: operation, repository: repository)
        }
    }

    package func worktrees(in repository: URL) async throws -> [Worktree] {
        try await perform(.worktrees(repository: repository), as: [Worktree].self)
    }

    package func addWorktree(at path: URL, newBranch branch: String, base: String, in repository: URL) async throws {
        _ = try await perform(
            .addWorktree(path: path, branch: branch, base: base, repository: repository),
            as: Empty.self
        )
    }

    package func removeWorktree(at path: URL, force: WorktreeRemovalForce, in repository: URL) async throws {
        _ = try await perform(.removeWorktree(path: path, force: force, repository: repository), as: Empty.self)
    }

    package func unlockWorktree(at path: URL, in repository: URL) async throws {
        _ = try await perform(.unlockWorktree(path: path, repository: repository), as: Empty.self)
    }

    package func repairWorktree(at path: URL, in repository: URL) async throws {
        _ = try await perform(.repairWorktree(path: path, repository: repository), as: Empty.self)
    }

    package func commonDir(in repository: URL) async throws -> URL {
        try await perform(.commonDir(repository: repository), as: URL.self)
    }

    package func untrackedPaths(matching patterns: [String], in repository: URL) async throws -> [String] {
        try await perform(.untrackedPaths(patterns: patterns, repository: repository), as: [String].self)
    }

    package func ignoredPaths(_ paths: [String], in repository: URL) async throws -> [String] {
        try await perform(.ignoredPaths(paths: paths, repository: repository), as: [String].self)
    }

    package func trackedFiles(under paths: [String], in repository: URL) async throws -> [String] {
        try await perform(.trackedFilesUnder(paths: paths, repository: repository), as: [String].self)
    }

    package func ignoreRule(of path: String, in repository: URL) async throws -> IgnoreRule? {
        try await perform(.ignoreRule(path: path, repository: repository), as: IgnoreRule?.self)
    }

    package func ignore(_ path: String, isFolder: Bool, in file: IgnoreFile, repository: URL) async throws
        -> IgnoreOutcome
    {
        try await perform(
            .ignore(path: path, isFolder: isFolder, file: file, repository: repository),
            as: IgnoreOutcome.self
        )
    }

    package func worktreeTree(in repository: URL) async throws -> String {
        try await perform(.worktreeTree(repository: repository), as: String.self)
    }

    package func symbolicLinks(_ paths: [String], at revision: String, in repository: URL) async throws -> Set<String> {
        try await perform(
            .symbolicLinks(paths: paths, revision: revision, repository: repository),
            as: Set<String>.self
        )
    }

    package func mergeStashes(in repository: URL) async throws -> [MergeStash] {
        try await perform(.mergeStashes(repository: repository), as: [MergeStash].self)
    }

    // MARK: - Details

    package func commitMessage(of commit: String, in repository: URL) async throws -> String {
        try await perform(.commitMessage(commit: commit, repository: repository), as: String.self)
    }

    package func mergeChanges(of merge: String, in repository: URL) async throws -> MergeCommitChanges {
        try await perform(.mergeChanges(commit: merge, repository: repository), as: MergeCommitChanges.self)
    }

    package func branches(containing commit: String, in repository: URL) async throws -> [String] {
        try await perform(.branchesContaining(commit: commit, repository: repository), as: [String].self)
    }

    package func userName(in repository: URL) async throws -> String? {
        try await perform(.userName(repository: repository), as: String?.self)
    }

    package func userEmail(in repository: URL) async throws -> String? {
        try await perform(.userEmail(repository: repository), as: String?.self)
    }

    package func trackedFiles(in repository: URL) async throws -> [String] {
        try await perform(.trackedFiles(repository: repository), as: [String].self)
    }

    package func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat] {
        try await perform(.numstatBetween(base: base, tip: tip, repository: repository), as: [DiffStat].self)
    }

    package func unpushedChangedFiles(of tip: String, in repository: URL) async throws -> [FileChange]? {
        try await perform(.unpushedChangedFiles(tip: tip, repository: repository), as: [FileChange]?.self)
    }

    package func unpushedCommits(of tip: String, in repository: URL) async throws -> [String] {
        try await perform(.unpushedCommits(tip: tip, repository: repository), as: [String].self)
    }

    package func changedFiles(ofCommits commits: [String], in repository: URL) async throws -> [String: CommitChanges] {
        try await perform(
            .changedFilesOfCommits(commits: commits, repository: repository),
            as: [String: CommitChanges].self
        )
    }

    package func changedFiles(over spans: [CommitSpan: [String]], in repository: URL) async throws
        -> [CommitSpan: [FileChange]]
    {
        try await perform(
            .changedFilesOverSpans(spans: spans, repository: repository),
            as: [CommitSpan: [FileChange]].self
        )
    }

    package func upstream(of branch: String, in repository: URL) async throws -> UpstreamRef? {
        try await perform(.upstream(branch: branch, repository: repository), as: UpstreamRef?.self)
    }

    package func remotes(in repository: URL) async throws -> [String] {
        try await perform(.remotes(repository: repository), as: [String].self)
    }

    package func pushRemote(of branch: String, in repository: URL) async throws -> String? {
        try await perform(.pushRemote(branch: branch, repository: repository), as: String?.self)
    }

    package func pushDefault(in repository: URL) async throws -> String? {
        try await perform(.pushDefault(repository: repository), as: String?.self)
    }

    package func createdFrom(_ branch: String, in repository: URL) async throws -> String? {
        try await perform(.createdFrom(branch: branch, repository: repository), as: String?.self)
    }

    // MARK: - Calls

    private func perform<Result: Codable & Sendable>(_ call: GitCall, as type: Result.Type) async throws -> Result {
        let client = client
        do {
            let method = RPCMethod<GitCall, Result>(call.method, changesState: call.changesState)
            guard call.streamsAnswer else { return try await client.call(method, call) }
            let opening = RPCMethod<GitCall, StreamedAnswer>(call.method, changesState: call.changesState)
            guard call.changesState else {
                let opened = try await client.open(opening, call)
                return try await StreamedAnswer.read(Result.self, from: opened.stream)
            }
            // A change runs to its end on the host: its outcome is read to the end too, whatever the caller does.
            return try await toItsEnd {
                let opened = try await client.open(opening, call)
                return try await StreamedAnswer.readOutcome(Result.self, from: opened.stream)
            }
        } catch let error as HostError {
            throw error.asThrownOnHost
        }
    }

    /// Calls with bytes too large for an RPC frame: they go up on a stream the call names.
    private func perform<Upload: Encodable & Sendable, Result: Codable & Sendable>(
        uploading upload: Upload,
        as type: Result.Type,
        _ call: @escaping @Sendable (UInt32) -> GitCall
    ) async throws -> Result {
        let bytes: [UInt8]
        do {
            bytes = Array(try RPCCoding.encoder.encode(upload))
        } catch {
            throw HostError.internal
        }
        do throws(HostError) {
            return try await client.call(uploading: bytes) { stream in
                let made = call(stream)
                return (RPCMethod<GitCall, Result>(made.method, changesState: made.changesState), made)
            }
        } catch {
            throw error.asThrownOnHost
        }
    }
}
