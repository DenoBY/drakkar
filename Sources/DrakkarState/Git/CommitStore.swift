import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// The log of the Git screens' stores.
let gitLog = DrakkarLog(.git)

@MainActor
package protocol CommitProject: GitCommandProject {
    var main: WorkspaceModel { get }
    var workspaces: [WorkspaceModel] { get }
    var mainName: String { get }
    var branchSummary: String { get }
    var dialog: ProjectDialog? { get }
    var viewState: ProjectViewState { get }
    var gitState: ProjectGitState { get }
    var creations: WorkspaceCreation { get }
    var windowApp: (any ProjectWindowApp)? { get }
    func projects(of copy: WorkspaceModel) -> [CopyProject]
    func copyStatus(of project: CopyProject, in copy: WorkspaceModel, among projects: [CopyProject]) async throws
        -> StatusSnapshot
    func refreshGit(of project: CopyProject) async
    func conflictMerge(_ path: String, of operation: GitOperation, in copy: URL)
        async throws(ConflictMergeFailure) -> ConflictMerge
    func applyConflictMerge(_ merge: ConflictMerge, text: String) async -> String?
    func conflictPick(_ path: String, of operation: GitOperation, in copy: URL)
        async throws(ConflictPickFailure) -> ConflictPick?
    func resolveConflict(_ pick: ConflictPick, choosing choice: ConflictChoice) async -> String?
}

extension ProjectStore: CommitProject {
    package func copyStatus(
        of project: CopyProject,
        in copy: WorkspaceModel,
        among projects: [CopyProject]
    ) async throws -> StatusSnapshot {
        try await status(of: project, in: copy, among: projects)
    }

    package func refreshGit(of project: CopyProject) async {
        await store(of: project)?.refreshGit()
    }
}

/// The Commit window: one copy's changes, the diff of one file, the message and Amend.
@Observable
package final class CommitStore {
    /// Where the window is in its work.
    package enum Phase: Sendable, Hashable {
        case loading
        case ready
        case committing
    }

    /// The project; weak, so a closed project is freed while its window or its commit is still kept.
    package private(set) weak var project: (any CommitProject)?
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
    /// The repositories of a copy of a folder of several, each committed by its own git with the one message.
    ///
    /// Empty for a copy of one repository. The files' paths start with the project's folder, `web/src/a.ts`.
    package private(set) var projects: [CopyProject] = []
    /// The projects of a copy of several with a merge or rebase stopped halfway: the commit waits for them.
    package private(set) var stoppedProjects: [String] = []
    /// What the last commit across projects did, a line per project with checked files.
    package private(set) var projectCommits: [ProjectCommit] = []

    /// Asks before Abort and Skip of the bar above the files; the window shows the questions as its delegate.
    @ObservationIgnored package let askFirst = AskFirst()
    @ObservationIgnored private let services: GitScreenServices
    @ObservationIgnored private let git: any GitClient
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
        project: any CommitProject,
        copy: WorkspaceModel? = nil,
        services: GitScreenServices,
        allFiles: Bool,
        message: String?
    ) {
        var services = services
        services.files = services.files.serving(project: project.project.root)
        self.project = project
        self.copy = copy ?? project.main
        self.services = services
        git = project.gitClient
        checkEverything = allFiles
        self.message = message ?? ""
    }

    // MARK: - Derived

    /// The branch the commit goes to; in the main checkout of a folder of several, the branch most projects
    /// are on and how many others.
    package var branch: String {
        if copy.isMain, let project { return project.branchSummary }
        return copy.branch ?? "HEAD"
    }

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
        project?.viewState.commitUnversionedFolds.isOpen(in: PathKey.normalized(copy.path)) ?? false
    }

    /// Opens or closes the copy's UNVERSIONED group.
    package func setUnversionedOpen(_ isOpen: Bool) {
        guard isOpen != isUnversionedOpen else { return }
        project?.viewState.commitUnversionedFolds.set(isOpen, in: PathKey.normalized(copy.path))
    }

    /// True when Commit can run: a message, and files or an amended message.
    package var canCommit: Bool {
        phase == .ready && operation == nil && stoppedProjects.isEmpty
            && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!included.isEmpty || isAmending)
    }

    /// True once read with nothing the window could commit or finish.
    ///
    /// No changed or untracked file, no stopped merge or rebase and no failed read to show: Commit… says so
    /// instead of opening an empty window.
    package var hasNothingToCommit: Bool {
        phase == .ready && changes.isEmpty && unversioned.isEmpty && operation == nil && stoppedProjects.isEmpty
            && error == nil
    }

    /// The files of the stopped merge or rebase not resolved yet, with the tooltip of their Resolve…: Merge…
    /// for a text file, the choices of Resolve conflict for any other kind.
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
        guard let project else { return [copy] }
        return [project.main] + project.workspaces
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
        guard let project else { return }
        let copy = copy
        let places = project.projects(of: copy)
        var read = Snapshot()
        do {
            read =
                places.isEmpty
                ? try await snapshot(of: copy.path) : try await snapshot(of: places, in: copy, project: project)
        } catch {
            read.error = ErrorText.of(error)
        }
        var pending: String?
        if copy.isMain, case .firstCommit(_, let request) = project.dialog {
            if let name = request.branchName {
                pending = name
            } else {
                pending = await project.creations.suggestedWorkspaceName()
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
        projects = places
        stoppedProjects = read.stopped
        error = read.error ?? Self.stoppedReason(read.stopped)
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
        /// Projects of a copy of several with a merge or rebase stopped halfway.
        var stopped: [String] = []
    }

    /// Why a commit across projects waits: `web: a merge or rebase is stopped …`; `nil` when none is.
    static func stoppedReason(_ stopped: [String]) -> String? {
        guard !stopped.isEmpty else { return nil }
        return "\(stopped.joined(separator: ", ")): a merge or rebase is stopped. "
            + "Finish it from the project's menu under Projects, then commit."
    }

    /// Reads each project of a copy of several, its paths behind its folder; a stopped merge or rebase in one
    /// is named, not finished here.
    private func snapshot(
        of places: [CopyProject],
        in copy: WorkspaceModel,
        project: any CommitProject
    ) async throws -> Snapshot {
        var read = Snapshot()
        for place in places {
            let status = try await project.copyStatus(of: place, in: copy, among: places)
            let stats = try await git.numstat(.workingTree, paths: [], in: place.folder)
            let split = Self.entries(from: status.changes, stats: stats)
            let operation = try await git.operationInProgress(in: place.folder)
            if operation != nil { read.stopped.append(place.name) }
            let behind = { (entry: GitFileEntry) in
                var entry = entry
                entry.path = place.prefix + entry.path
                entry.oldPath = entry.oldPath.map { place.prefix + $0 }
                return entry
            }
            read.changes += Self.resolving(split.tracked, in: operation).map(behind)
            // Counted from the copy's folder, which holds the project's under its name.
            read.unversioned += await counted(split.untracked.map(behind), in: copy.path)
        }
        return read
    }

    private func snapshot(of root: URL) async throws -> Snapshot {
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
                gitLog.error("Last commit message unreadable", error: error)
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
            // In a copy of several repositories the file's own project tells its diff.
            let place = CopyProject.project(of: path, in: projects)
            let paths = ([path] + (entry.oldPath.map { [$0] } ?? [])).map { place?.path(of: $0) ?? $0 }
            do {
                diff = try await git.diff(
                    .workingTree,
                    paths: paths,
                    contextLines: Self.contextLines,
                    in: place?.folder ?? root
                )
                .map { diff in
                    var diff = diff
                    diff.change = place?.prefixed(diff.change) ?? diff.change
                    return diff
                }
                .first { $0.change.path == path }
            } catch {
                // The list still works; the panel shows the file without lines.
                gitLog.error("Diff of a changed file failed", error: error)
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

    /// Counts the files changed since the stop that Abort loses besides the resolutions; `nil` when git could not.
    package func changesSinceStop(_ operation: GitOperation) async -> Int? {
        await project?.gitState.changesSinceStop(operation, in: copy)
    }

    /// What Abort or Skip of `operation` asks first: the files changed since the stop, counted afresh.
    ///
    /// - Returns: The question; `.drop` when the stop changed, or ended, while counted.
    package func stopQuestion(
        _ exit: OperationExit,
        of operation: GitOperation
    ) async -> AskFirstReading<GitOperation> {
        let changes = await changesSinceStop(operation)
        // Re-check after await: the stop may have moved on, or ended, while counted.
        guard self.operation?.isSameStop(as: operation) == true else { return .drop }
        return .ask(StopQuestion(exit: exit, operation: operation, changes: changes), operation)
    }

    /// Abort or Skip of the stop the bar shows: counts what it loses with the bar's buttons waiting, asks through
    /// ``askFirst``, then ends the stop the question named.
    ///
    /// - Returns: The count and, once confirmed, the end; `nil` when there is no stop, or another count runs.
    @discardableResult
    package func endStop(_ exit: OperationExit) -> Task<Void, Never>? {
        guard let operation else { return nil }
        return askFirst.perform(
            read: { await self.stopQuestion(exit, of: operation) },
            run: { stop in
                switch exit {
                case .abort: await self.abortOperation(stop)
                case .skip: await self.skipOperation(stop)
                }
            }
        )
    }

    /// Undoes the stopped merge or rebase after the user confirmed it, then reads the copy again;
    /// a refusal shows under the message.
    package func abortOperation(_ operation: GitOperation) async {
        await finishOperation { project, copy in await project.gitState.abortOperation(operation, in: copy) }
    }

    /// Finishes the stopped merge, or replays the rest of the rebase, then reads the copy again;
    /// a refusal shows under the message.
    package func continueOperation(_ operation: GitOperation) async {
        await finishOperation { project, copy in await project.gitState.continueOperation(operation, in: copy) }
    }

    /// Leaves out the commit the rebase stopped on after the user confirmed it, then reads the copy again;
    /// a refusal shows under the message.
    package func skipOperation(_ operation: GitOperation) async {
        await finishOperation { project, copy in await project.gitState.skipOperation(operation, in: copy) }
    }

    /// Returns true when Resolve… of `path` opens Merge…: a text file the stop still waits on; any other
    /// conflict opens Resolve conflict (``openConflict(_:)``).
    package func opensMerge(_ path: String) -> Bool {
        operation.map { ConflictMerge.opens(path, of: $0) } ?? false
    }

    /// Reads `path` of the stop for Merge… (Resolve… of a text conflict); `nil` when it does not open, the
    /// reason under the message.
    package func openMerge(_ path: String) async -> ConflictMerge? {
        guard phase == .ready, let operation, ConflictMerge.opens(path, of: operation) else { return nil }
        let copy = copy
        do {
            guard let project else { return nil }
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

    /// Reads `path` of the stop for Resolve conflict (Resolve… of a conflict no edit of the file resolves);
    /// `nil` when it does not open, the reason under the message.
    ///
    /// Either path of a file against a link opens the pair. A conflict resolved meanwhile reads the copy again.
    package func openConflict(_ path: String) async -> ConflictPick? {
        guard phase == .ready, let operation, operation.conflictedPaths.contains(path), !opensMerge(path) else {
            return nil
        }
        let copy = copy
        do {
            guard let project else { return nil }
            let pick = try await project.conflictPick(path, of: operation, in: copy.path)
            // Re-check after await: another copy may have been picked meanwhile.
            guard copy === self.copy else { return nil }
            if pick == nil { await load() }
            return pick
        } catch {
            if copy === self.copy { self.error = error.detail }
            return nil
        }
    }

    /// Resolves the conflict of `pick` with `choice`, after the question it asked when it loses work, then
    /// reads the copy again; a refusal shows under the message.
    package func resolveConflict(_ pick: ConflictPick, choosing choice: ConflictChoice) async {
        await finishOperation { project, _ in await project.resolveConflict(pick, choosing: choice) }
    }

    private func finishOperation(_ run: @MainActor (any CommitProject, WorkspaceModel) async -> String?) async {
        guard let project, phase == .ready else { return }
        phase = .committing
        let copy = copy
        let failure = await run(project, copy)
        // Re-check after await: another copy may have been picked meanwhile; it was read afresh.
        guard copy === self.copy else { return }
        // Git is done: Cancel and the project's other Git actions need not wait for the reading.
        phase = .loading
        await load()
        error = failure
    }

    // MARK: - Commit

    /// Commits the checked files; returns false and sets ``error`` when git refuses.
    ///
    /// In a copy of several repositories each project with checked files gets a commit with the message;
    /// ``projectCommits`` says how each went.
    package func commit() async -> Bool {
        guard canCommit else { return false }
        phase = .committing
        error = nil
        errorOutput = []
        projectCommits = []
        let paths = included.flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) }
        guard projects.isEmpty else { return await commitInProjects(paths) }
        do {
            _ = try await git.commit(
                message: message,
                paths: paths,
                amend: isAmending,
                in: copy.path
            )
        } catch {
            if let failure = ProjectGitState.longFailure(of: error) {
                self.error = "git commit exited with \(failure.status). Nothing was committed."
                errorOutput = failure.lines
            } else {
                self.error = ErrorText.of(error)
            }
            phase = .ready
            return false
        }
        await project?.refreshGit()
        phase = .ready
        return true
    }

    /// Commits `paths` in each project that holds some, one after another; a project git refuses leaves the
    /// others committed, and the window stays open with what is left.
    ///
    /// - Returns: True when every project committed.
    private func commitInProjects(_ paths: [String]) async -> Bool {
        let groups = CopyProject.split(paths, in: projects)
        var results: [ProjectCommit] = []
        var failures: [(project: String, error: any Error)] = []
        for (place, paths) in groups {
            let files = included.count { CopyProject.project(of: $0.path, in: projects)?.prefix == place.prefix }
            do {
                let hash = try await git.commit(
                    message: message,
                    paths: paths,
                    amend: false,
                    in: place.folder
                )
                results.append(ProjectCommit(project: place.name, files: files, hash: hash))
            } catch {
                results.append(ProjectCommit(project: place.name, files: files, hash: nil))
                failures.append((place.name, error))
            }
        }
        projectCommits = results
        for place in groups.map(\.project) {
            await project?.refreshGit(of: place)
        }
        guard !failures.isEmpty else {
            phase = .ready
            return true
        }
        let committed = results.filter { $0.hash != nil }.map(\.project)
        // What is committed leaves the list; what is not stays checked for another try.
        await load()
        error = Self.partialFailure(committed: committed, failures: failures)
        if failures.count == 1, let failure = ProjectGitState.longFailure(of: failures[0].error) {
            errorOutput = failure.lines
        }
        return false
    }

    /// `Committed in api. Not committed in web: …`, or only the failures when nothing was committed.
    private static func partialFailure(committed: [String], failures: [(project: String, error: any Error)]) -> String {
        let failed = failures.map { failure in
            let reason =
                ProjectGitState.longFailure(of: failure.error).map { "git commit exited with \($0.status)" }
                ?? ErrorText.of(failure.error)
            return "Not committed in \(failure.project): \(reason)."
        }
        let done = committed.isEmpty ? [] : ["Committed in \(committed.joined(separator: ", "))."]
        return (done + failed).joined(separator: " ")
    }
}

/// How the commit across projects went in one project.
package struct ProjectCommit: Sendable, Hashable {
    package var project: String
    /// The checked files of the project.
    package var files: Int
    /// The commit made, `nil` when git refused.
    package var hash: String?
}
