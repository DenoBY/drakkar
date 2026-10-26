import DrakkarCore
import DrakkarServices
import Foundation
import Observation
import os

/// Logger of the Git screens' stores.
let gitLog = Logger(subsystem: "dev.drakkar", category: "git")

/// The Commit window: one copy's changes, the diff of one file, the message and Amend.
@Observable
package final class CommitStore {
    /// Where the window is in its work.
    package enum Phase: Sendable, Hashable {
        case loading
        case ready
        case committing
    }

    package let project: ProjectStore
    /// The copy committed in: the main checkout or a workspace.
    package private(set) var copy: WorkspaceModel
    package private(set) var phase = Phase.loading
    /// Tracked files with changes: CHANGES.
    package private(set) var changes: [GitFileEntry] = []
    /// Files git does not track yet: UNVERSIONED.
    package private(set) var unversioned: [GitFileEntry] = []
    /// Paths in the commit; they keep their boxes when another copy is picked and lists them too.
    package private(set) var checked: Set<String> = []
    package private(set) var selectedPath: String?
    /// Diff of the selected file, `nil` while it loads.
    package private(set) var selectedDiff: FileDiff?
    /// Lines of the selected file as it is now, for folded context.
    package private(set) var selectedLines: [String]?
    /// The message in the field; the window writes it back as the user types.
    package var message: String
    package private(set) var isAmending = false
    /// The commit Amend would change.
    package private(set) var lastCommit: Commit?
    /// True when the last commit is already on the upstream, so amending it needs a forced push.
    package private(set) var lastCommitIsPushed = false
    /// Commits the branch has that its upstream lacks.
    package private(set) var ahead = 0
    /// The branch's upstream, such as `origin/main`.
    package private(set) var upstream: String?
    /// True before the repository has any commit.
    package private(set) var isFirstCommit = false
    /// True when there is a remote to push to.
    package private(set) var canPush = false
    /// The workspace made right after this commit, when New workspace asked for a first commit.
    package private(set) var pendingWorkspace: String?
    /// Why the last commit failed, shown under the message.
    package private(set) var error: String?
    /// What git printed when the commit failed, when it printed more than one line.
    package private(set) var errorOutput: [String] = []
    /// The merge or rebase stopped halfway in the copy: the bar above the files finishes it, and the
    /// window's own Commit waits.
    package private(set) var operation: GitOperation?

    @ObservationIgnored private let services: GitScreenServices
    @ObservationIgnored private var lastCommitMessage = ""
    @ObservationIgnored private var messageBeforeAmend = ""
    @ObservationIgnored private let checkEverything: Bool

    /// Untracked files whose lines are counted for the list; reading more would slow opening.
    private static let countedUntracked = 200
    private static let contextLines = 3

    /// Creates the window's model; ``load()`` fills it.
    ///
    /// - Parameters:
    ///   - project: The project committed in.
    ///   - copy: The copy whose changes are committed; the main checkout when `nil`.
    ///   - services: Message and file reads.
    ///   - allFiles: Checks every file, untracked ones included, as for a first commit.
    ///   - message: Message to start with.
    package init(
        project: ProjectStore,
        copy: WorkspaceModel? = nil,
        services: GitScreenServices,
        allFiles: Bool,
        message: String?
    ) {
        self.project = project
        self.copy = copy ?? project.main
        self.services = services
        checkEverything = allFiles
        self.message = message ?? ""
    }

    // MARK: - Derived

    /// The branch the commit goes to.
    package var branch: String { copy.isMain ? project.mainName : copy.branch ?? "HEAD" }

    /// Files in the commit, in list order.
    package var included: [GitFileEntry] {
        (changes + unversioned).filter { checked.contains($0.path) }
    }

    /// Lines added by the files in the commit.
    package var includedAdditions: Int { included.reduce(0) { $0 + ($1.additions ?? 0) } }
    /// Lines removed by the files in the commit.
    package var includedDeletions: Int { included.reduce(0) { $0 + ($1.deletions ?? 0) } }

    /// The selected file.
    package var selected: GitFileEntry? {
        (changes + unversioned).first { $0.path == selectedPath }
    }

    /// True when the copy's UNVERSIONED group shows its files; it starts closed and the copy keeps it
    /// while Drakkar runs, apart from Review's.
    package var isUnversionedOpen: Bool {
        project.commitUnversionedFolds.isOpen(in: PathKey.normalized(copy.path))
    }

    /// Opens or closes the copy's UNVERSIONED group.
    package func setUnversionedOpen(_ isOpen: Bool) {
        guard isOpen != isUnversionedOpen else { return }
        project.commitUnversionedFolds.set(isOpen, in: PathKey.normalized(copy.path))
    }

    /// True when Commit can run: a message, and files or an amended message.
    package var canCommit: Bool {
        phase == .ready && operation == nil && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!included.isEmpty || isAmending)
    }

    /// The files of the stopped merge or rebase not resolved yet, with the tooltip of their Resolve…:
    /// Files for a text file with markers, a terminal for any other kind.
    package var resolveHints: [String: String] {
        guard let operation else { return [:] }
        return Dictionary(
            operation.conflictedPaths.map { ($0, OperationText.resolveHint($0, of: operation)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    // MARK: - Loading

    /// The copies the window can commit in: the main checkout, then the workspaces.
    package var copies: [WorkspaceModel] {
        [project.main] + project.workspaces
    }

    /// Commits in another copy: reads its changes and keeps the typed message.
    package func pick(_ copy: WorkspaceModel) async {
        guard copy !== self.copy, phase != .committing else { return }
        // Amend means the last commit of the copy left behind.
        if isAmending {
            isAmending = false
            message = messageBeforeAmend
        }
        self.copy = copy
        phase = .loading
        await load()
    }

    /// Reads the changes, the last commit and the first file's diff.
    package func load() async {
        let copy = copy
        var read = Snapshot()
        do {
            read = try await snapshot(of: copy.path)
        } catch {
            read.error = ProjectStore.message(of: error)
        }
        var pending: String?
        if copy.isMain, case .firstCommit(_, let request) = project.dialog {
            if let name = request.branchName {
                pending = name
            } else {
                pending = await project.suggestedWorkspaceName()
            }
        }
        // Re-check after await: another copy may have been picked meanwhile.
        guard copy === self.copy else { return }
        let known = Set((changes + unversioned).map(\.path))
        let paths = (read.changes + read.unversioned).map(\.path)
        // A conflicted file is never checked for the user: committing it marks it resolved, markers and all.
        let conflicted = Set(read.changes.filter { $0.kind == .conflicted }.map(\.path))
        checked = FileChecks.carried(
            checked,
            known: known,
            into: paths,
            defaults: Set(checkEverything ? paths : read.changes.map(\.path)).subtracting(conflicted)
        )
        // A kept untracked file under a closed UNVERSIONED group gives way to the first tracked one.
        let hidden = !isUnversionedOpen && !read.changes.isEmpty ? Set(read.unversioned.map(\.path)) : []
        let kept = selectedPath.flatMap { paths.contains($0) && !hidden.contains($0) ? $0 : nil }
        changes = read.changes
        unversioned = read.unversioned
        isFirstCommit = read.isFirstCommit
        upstream = read.upstream
        ahead = read.ahead
        lastCommitIsPushed = read.upstream != nil && read.ahead == 0
        lastCommit = read.lastCommit
        lastCommitMessage = read.lastCommitMessage
        canPush = read.canPush
        error = read.error
        errorOutput = []
        operation = read.operation
        pendingWorkspace = pending
        selectedPath = nil
        selectedDiff = nil
        selectedLines = nil
        phase = .ready
        // The first file the tree shows: folders come before files at every level.
        let first = [changes, unversioned].lazy.compactMap { ReviewTree.ordered($0.map(ReviewFile.init)).first }.first
        if let path = kept ?? first?.path {
            // A copy with only untracked files opens their group on its first file; a file kept across a
            // reload leaves the fold as it is.
            if kept == nil, unversioned.contains(where: { $0.path == path }) { setUnversionedOpen(true) }
            select(path)
        }
    }

    /// What ``load()`` reads of one copy.
    private struct Snapshot {
        var changes: [GitFileEntry] = []
        var unversioned: [GitFileEntry] = []
        var isFirstCommit = false
        var upstream: String?
        var ahead = 0
        var lastCommit: Commit?
        var lastCommitMessage = ""
        var canPush = false
        var error: String?
        var operation: GitOperation?
    }

    private func snapshot(of root: URL) async throws -> Snapshot {
        let git = project.services.git
        var read = Snapshot()
        let status = try await git.status(in: root)
        let stats = try await git.numstat(.workingTree, paths: [], in: root)
        let split = Self.entries(from: status.changes, stats: stats)
        read.operation = try await git.operationInProgress(in: root)
        read.changes = Self.resolving(split.tracked, in: read.operation)
        read.unversioned = await counted(split.untracked, in: root)
        read.isFirstCommit = status.head == nil
        // A gone upstream has no commits, so the last commit is not on it and Amend needs no forced push.
        read.upstream = status.existingUpstream
        read.ahead = status.ahead
        if let head = status.head {
            read.lastCommit = try await git.log(LogQuery(scope: .head, limit: 1), in: root).first
            do {
                read.lastCommitMessage = try await services.details.commitMessage(of: head, in: root)
            } catch {
                // Amending with the subject alone would drop the body, so Amend is not offered.
                gitLog.error("Last commit message unreadable: \(String(describing: error), privacy: .private)")
                read.lastCommit = nil
            }
        }
        let refs = try await git.refs(in: root)
        read.canPush = status.upstream != nil || refs.contains { $0.kind == .remote }
        return read
    }

    /// Splits status entries into tracked and untracked files with their line counts.
    ///
    /// A file changed both in the index and the work tree comes once; a new file stays new
    /// whatever happened to it after it was staged.
    package static func entries(
        from changes: [FileChange],
        stats: [DiffStat]
    ) -> (tracked: [GitFileEntry], untracked: [GitFileEntry]) {
        var order: [String] = []
        var kinds: [String: [FileChange]] = [:]
        for change in changes {
            if kinds[change.path] == nil { order.append(change.path) }
            kinds[change.path, default: []].append(change)
        }
        let counts = Dictionary(stats.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var tracked: [GitFileEntry] = []
        var untracked: [GitFileEntry] = []
        for path in order {
            let entries = kinds[path] ?? []
            let all = Set(entries.map(\.kind))
            if all == [.untracked] {
                untracked.append(GitFileEntry(path: path, kind: .untracked, additions: nil, deletions: 0))
                continue
            }
            let kind: FileChangeKind =
                [.conflicted, .added, .renamed, .copied, .deleted].first { all.contains($0) } ?? .modified
            let stat = counts[path]
            tracked.append(
                GitFileEntry(
                    path: path,
                    oldPath: entries.compactMap(\.oldPath).first,
                    kind: kind,
                    additions: stat?.additions,
                    deletions: stat?.deletions
                )
            )
        }
        return (tracked, untracked)
    }

    /// Shows an unmerged file of a stopped merge or rebase that is resolved, a text file whose markers are
    /// gone, as modified: Continue marks it resolved.
    package static func resolving(_ entries: [GitFileEntry], in operation: GitOperation?) -> [GitFileEntry] {
        guard let operation else { return entries }
        let unresolved = Set(operation.conflictedPaths)
        return entries.map { entry in
            var entry = entry
            if entry.kind == .conflicted, !unresolved.contains(entry.path) { entry.kind = .modified }
            return entry
        }
    }

    /// Counts the lines of untracked files, which `numstat` does not see.
    private func counted(_ files: [GitFileEntry], in root: URL) async -> [GitFileEntry] {
        var result = files
        for index in result.indices.prefix(Self.countedUntracked) {
            let data = await services.files.read(
                root.appending(path: result[index].path),
                limit: GitFileText.byteLimit + 1
            )
            result[index].additions = GitFileText(data: data).lines?.count
        }
        return result
    }

    // MARK: - Choices

    /// Shows the diff of `path`.
    package func select(_ path: String) {
        guard selectedPath != path || selectedDiff == nil else { return }
        selectedPath = path
        selectedDiff = nil
        selectedLines = nil
        Task { await loadDiff(of: path) }
    }

    private func loadDiff(of path: String) async {
        guard let entry = (changes + unversioned).first(where: { $0.path == path }) else { return }
        let root = copy.path
        let text = GitFileText(
            data: entry.kind == .deleted
                ? nil : await services.files.read(root.appending(path: path), limit: GitFileText.byteLimit + 1)
        )
        let diff: FileDiff?
        if entry.kind == .untracked {
            diff = .untracked(path: path, lines: text.lines)
        } else {
            let paths = [path] + (entry.oldPath.map { [$0] } ?? [])
            do {
                diff = try await project.services.git.diff(
                    .workingTree,
                    paths: paths,
                    contextLines: Self.contextLines,
                    in: root
                ).first { $0.change.path == path }
            } catch {
                // The list still works; the panel shows the file without lines.
                gitLog.error("Diff of a changed file failed: \(String(describing: error), privacy: .private)")
                diff = nil
            }
        }
        // Re-check after await: another file or copy may have been picked meanwhile.
        guard selectedPath == path, root == copy.path else { return }
        selectedDiff = diff ?? FileDiff(change: FileChange(path: path, kind: entry.kind), hunks: [])
        selectedLines = entry.kind == .deleted ? [] : text.lines
    }

    /// Puts files in the commit, or leaves them all out when every one is in: the box of a file,
    /// a folder or a section.
    package func toggle(_ paths: [String]) {
        checked = FileChecks.toggled(paths, in: checked)
    }

    /// Turns Amend on or off; on brings the last commit's message into the field.
    package func setAmending(_ on: Bool) {
        guard on != isAmending, lastCommit != nil else { return }
        isAmending = on
        if on {
            messageBeforeAmend = message
            message = lastCommitMessage
        } else {
            message = messageBeforeAmend
        }
    }

    // MARK: - Merge or rebase in progress

    /// Counts the files changed since the stop that Abort loses besides the resolutions.
    package func changesSinceStop(_ operation: GitOperation) async -> Int {
        await project.changesSinceStop(operation, in: copy)
    }

    /// Undoes the stopped merge or rebase after the user confirmed it, then reads the copy again;
    /// a refusal shows under the message.
    package func abortOperation(_ operation: GitOperation) async {
        await finishOperation { project, copy in await project.abortOperation(operation, in: copy) }
    }

    /// Finishes the stopped merge, or replays the rest of the rebase, then reads the copy again;
    /// a refusal shows under the message.
    package func continueOperation(_ operation: GitOperation) async {
        await finishOperation { project, copy in await project.continueOperation(operation, in: copy) }
    }

    /// Leaves out the commit the rebase stopped on after the user confirmed it, then reads the copy again;
    /// a refusal shows under the message.
    package func skipOperation(_ operation: GitOperation) async {
        await finishOperation { project, copy in await project.skipOperation(operation, in: copy) }
    }

    /// Returns true when Resolve… of `path` opens Merge…: a text file the stop still waits on.
    package func opensMerge(_ path: String) -> Bool {
        operation.map { ConflictMerge.opens(path, of: $0) } ?? false
    }

    /// Reads `path` of the stop for Merge… (Resolve… of a text conflict); `nil` when it does not open, the
    /// reason under the message.
    package func openMerge(_ path: String) async -> ConflictMerge? {
        guard phase == .ready, let operation, ConflictMerge.opens(path, of: operation) else { return nil }
        let copy = copy
        do {
            let merge = try await project.conflictMerge(path, of: operation, in: copy.path)
            // Re-check after await: another copy may have been picked meanwhile.
            return copy === self.copy ? merge : nil
        } catch {
            if copy === self.copy { self.error = error.detail }
            return nil
        }
    }

    /// Resolves the file of `merge` with Merge…'s result `text` (Apply), then reads the copy again; a refusal
    /// shows under the message.
    package func applyMerge(_ merge: ConflictMerge, text: String) async {
        await finishOperation { project, _ in await project.applyConflictMerge(merge, text: text) }
    }

    private func finishOperation(_ run: (ProjectStore, WorkspaceModel) async -> String?) async {
        guard phase == .ready else { return }
        phase = .committing
        let copy = copy
        let failure = await run(project, copy)
        // Re-check after await: another copy may have been picked meanwhile; it was read afresh.
        guard copy === self.copy else { return }
        await load()
        error = failure
    }

    // MARK: - Commit

    /// Commits the checked files; returns false and sets ``error`` when git refuses.
    package func commit() async -> Bool {
        guard canCommit else { return false }
        phase = .committing
        error = nil
        errorOutput = []
        let paths = included.flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) }
        do {
            _ = try await project.services.git.commit(
                message: message,
                paths: paths,
                amend: isAmending,
                in: copy.path
            )
        } catch {
            if let failure = ProjectStore.longFailure(of: error) {
                self.error = "git commit exited with \(failure.status). Nothing was committed."
                errorOutput = failure.lines
            } else {
                self.error = ProjectStore.message(of: error)
            }
            phase = .ready
            return false
        }
        await project.refreshGit()
        phase = .ready
        return true
    }
}
