import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// The Date filter of the Git log.
package enum LogDateFilter: Sendable, Hashable {
    case last24Hours
    case last7Days
    case last30Days
    /// Whole days from `from` to `to`, both included.
    case range(from: Date, to: Date)

    /// The bounds to pass to git.
    func bounds(now: Date, calendar: Calendar) -> (since: Date?, until: Date?) {
        switch self {
        case .last24Hours: (now.addingTimeInterval(-24 * 3600), nil)
        case .last7Days: (now.addingTimeInterval(-7 * 24 * 3600), nil)
        case .last30Days: (now.addingTimeInterval(-30 * 24 * 3600), nil)
        case .range(let from, let to):
            (
                calendar.startOfDay(for: from),
                calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: to))?.addingTimeInterval(-1)
            )
        }
    }
}

/// A branch the log is filtered by.
package struct LogBranch: Sendable, Hashable {
    /// A branch, remote branch or tag.
    package var ref: String
    /// The project of a folder of several the ref is of; `nil` for the ref in every project that has it.
    package var project: String?

    package init(ref: String, project: String? = nil) {
        self.ref = ref
        self.project = project
    }

    /// The tree's `HEAD (current branch)` row as a filter: the commits of whatever is checked out.
    package static let head = "HEAD"

    /// True when this filter entry shows `other`: the same ref, of its project or of every project.
    func covers(_ other: LogBranch) -> Bool {
        ref == other.ref && (project == nil || project == other.project)
    }
}

/// Filters of the Git log; they apply together.
package struct LogFilters: Sendable, Hashable {
    /// The branches whose commits show; empty for all of them.
    package var branches: [LogBranch] = []
    /// An author name.
    package var author: String?
    package var date: LogDateFilter?
    /// Files and folders (ending with `/`) the commits must touch.
    package var paths: [String] = []
    /// Text in the subject or the start of the hash.
    package var text = ""
    /// Projects of a folder of several repositories whose commits show; empty for all of them.
    package var projects: Set<String> = []

    package init() {}

    /// True when any filter is set.
    package var isActive: Bool {
        !branches.isEmpty || author != nil || date != nil || !paths.isEmpty || !text.isEmpty || !projects.isEmpty
    }

    /// True when the filters drop commits from inside the history, so the graph has gaps.
    package var cutsHistory: Bool {
        author != nil || date != nil || !paths.isEmpty || !text.isEmpty
    }

    /// True when the filter shows `branch`.
    package func contains(_ branch: LogBranch) -> Bool {
        branches.contains { $0.covers(branch) }
    }

    /// The filters git applies; the text and the projects are matched here.
    var gitSide: LogFilters {
        var copy = self
        copy.text = ""
        copy.projects = []
        return copy
    }
}

/// What the Git log opens on.
package enum GitLogFocus: Sendable, Hashable {
    /// The log filtered to a branch.
    case branch(String)
    /// A commit selected, by its hash or the start of it; in the project of that name of a folder of several
    /// when one is given.
    case commit(String, project: String? = nil)
}

/// An author of the log and how many commits they made.
package struct AuthorCount: Sendable, Hashable {
    package var name: String
    package var commits: Int
}

@MainActor
package protocol GitLogProject: AnyObject {
    var project: Project { get }
    var main: WorkspaceModel { get }
    var repository: RepositoryState { get }
    var gitClient: any GitClient { get }
    var gitState: ProjectGitState { get }
    var placeScreens: PlaceScreens? { get }
    var windowApp: (any ProjectWindowApp)? { get }
    var mainStop: MainStop? { get }
    var notice: ProjectNotice? { get }
    var rootRepositories: [RootRepository] { get }
    var loggedRepositories: [any GitLogRepository] { get }
    func repositoryFolder(of name: String?) -> URL?
    /// Returns the store that reads the repository `name` of a folder of several; the project's own for `nil`.
    func repositoryStore(named name: String?) -> ProjectStore?
}

@MainActor
package protocol GitLogRepository: AnyObject {
    var main: WorkspaceModel { get }
    var gitState: ProjectGitState { get }
}

extension ProjectStore: GitLogRepository {}

extension ProjectStore: GitLogProject {
    package var loggedRepositories: [any GitLogRepository] { [self] + members }

    package func repositoryStore(named name: String?) -> ProjectStore? {
        guard let name else { return self }
        return rootRepositories.first { $0.project.name == name }?.store
    }
}

/// The notice of the project, which the Git log sets from inside State only: a view never writes it.
@MainActor
protocol GitLogNoticeSlot: AnyObject {
    var notice: ProjectNotice? { get set }
}

extension ProjectStore: GitLogNoticeSlot {}

/// The Git log panel ⌘9: branches, commits with the graph, the files of the selected commit.
@Observable
package final class GitLogStore {
    /// The project; weak, so a closed project is freed while its panel model is still kept.
    package private(set) weak var project: (any GitLogProject)?
    @ObservationIgnored private weak var noticeSlot: (any GitLogNoticeSlot)?
    package var filters = LogFilters() {
        didSet {
            guard filters != oldValue else { return }
            if filters.gitSide != oldValue.gitSide {
                readLimit = Self.limit
                Task { await reload() }
            } else {
                applyText(readFilesAfter: Self.typingPause)
            }
        }
    }
    package internal(set) var refs: [BranchRef] = []
    /// Names of the configured remotes, to split remote branch names; of every project in a folder of several.
    package internal(set) var remotes: [String] = []
    /// The local branches merged into HEAD or their upstream, which Delete removes without asking; empty in a
    /// folder of several, whose projects each have their own in ``projects``.
    package internal(set) var merged = MergedBranches()
    /// The repositories of a folder of several with commits, each with its branches; empty for one repository,
    /// whose branches are ``refs``.
    package internal(set) var projects: [LogProject] = []
    /// Commits read of each project of a folder of several, by name, for the Project filter.
    package internal(set) var projectCounts: [String: Int] = [:]
    /// Commits shown, newest first.
    package private(set) var commits: [Commit] = []
    /// The graph cell of each shown commit; empty when the filters cut the history.
    package private(set) var graph: [GraphRow] = []
    /// True when the log has more commits than were read.
    package internal(set) var isTruncated = false
    package private(set) var selectedHash: String?
    /// Counts the commits ``reveal(_:in:)`` selected, so the panel scrolls each one into view.
    package private(set) var revealCount = 0
    /// The project of the selected commit in a folder of several repositories.
    package private(set) var selectedProject: String?
    /// Files of the selected commit; of a merge commit, those it changed against every parent.
    package private(set) var selectedFiles: [GitFileEntry] = []
    /// The groups of a selected merge commit, a parent each; empty for any other commit.
    package private(set) var selectedParents: [MergeParentFiles] = []
    /// The selected commit's message without its subject, the first paragraph; empty until read or without one.
    package private(set) var selectedBody = ""
    /// Branches that hold the selected commit: `HEAD` first when it does, then the default branch; empty until
    /// read.
    package private(set) var selectedBranches: [String] = []
    /// Authors of the log, most commits first.
    package internal(set) var authors: [AuthorCount] = []
    /// `user.name` of the repository, for the `me` choice.
    package internal(set) var userName: String?
    /// Files git tracks, for the Paths filter; `nil` until asked for.
    package private(set) var trackedFiles: [String]?
    package private(set) var isLoading = true
    /// False before the repository's first commit.
    package internal(set) var hasCommits = true
    package internal(set) var error: String?
    /// True while branches are deleted, brought back or renamed: another change of branches meanwhile is ignored.
    package internal(set) var isChangingBranches = false
    /// True while Fetch and refresh runs: a click meanwhile does nothing.
    package internal(set) var isFetching = false
    /// True while the stop bar's Abort, Skip or Continue runs, or what Abort or Skip loses is counted: the bar's
    /// buttons wait.
    package private(set) var isFinishingOperation = false

    /// What the panel calls: its place's over the client its server is reached through now (``ProjectStore/take(_:)``),
    /// else those it was made with.
    var services: GitScreenServices { project?.placeScreens?.git ?? madeWith }
    @ObservationIgnored private let madeWith: GitScreenServices
    @ObservationIgnored var loaded: [Commit] = []
    @ObservationIgnored private(set) var generation = 0
    /// Counts selections, so a read for a commit selected before is dropped.
    @ObservationIgnored private var selectionGeneration = 0
    /// Reads the files, the message and the branches of the selected commit.
    @ObservationIgnored private var selectionTask: Task<Void, Never>?
    /// Reads the message and the branches of the selected commit again after a reload.
    @ObservationIgnored private var rereadTask: Task<Void, Never>?
    /// The commit ``reveal(_:in:)`` selects once a read of the log has it.
    @ObservationIgnored private var revealing: CommitPick?
    /// Commits read per repository: ``limit``, more once ``reveal(_:in:)`` read back to an old commit, until the
    /// filters git applies change; so later reloads keep that commit.
    @ObservationIgnored var readLimit = limit

    /// Commits read per query; the log says when there are more.
    package static let limit = 1000

    /// The most commits per repository ``reveal(_:in:)`` reads back to: an older commit is not looked for,
    /// as laying out the graph of a longer history would hold up the window.
    package static let revealLimit = 64 * limit

    /// How long typing in the search pauses before the files of the commit it selected are read.
    static let typingPause = Duration.milliseconds(150)

    /// Creates the panel's model; ``reload()`` fills it.
    package init(project: any GitLogProject, services: GitScreenServices) {
        self.project = project
        noticeSlot = project as? any GitLogNoticeSlot
        madeWith = services
    }

    func show(gitLogNotice notice: ProjectNotice?) {
        noticeSlot?.notice = notice
    }

    /// The selected commit.
    package var selected: Commit? {
        commits.first { $0.hash == selectedHash && $0.project == selectedProject }
    }

    /// True for a folder of several repositories: commits of all of them, the Project column and filter.
    package var isMultiRepo: Bool {
        !projects.isEmpty
    }

    /// Reads refs and the commits that pass the filters again.
    package func reload() async {
        generation += 1
        let current = generation
        guard let project else { return }
        // A reload that keeps the selection reads its branches again: a commit or a fetch moves them.
        let selection = selectionGeneration
        defer { if current == generation { rereadSelection(since: selection) } }
        if case .multiRepo = project.repository {
            await reloadProjects(project.rootRepositories, generation: current)
        } else {
            projects = []
            projectCounts = [:]
            await reloadRepository(of: project, generation: current)
        }
        // Re-check after await: a newer reload may have started meanwhile.
        guard current == generation else { return }
        isLoading = false
        applyText()
        guard revealing != nil else { return }
        if isTruncated, error == nil, readLimit < Self.revealLimit {
            // The commit is older than those read: read twice as far back.
            readLimit = min(readLimit * 2, Self.revealLimit)
            await reload()
        } else {
            // It is not in the history the log shows, or too far back.
            revealing = nil
        }
    }

    /// Drops the reloads under way: what they read is not applied.
    ///
    /// The caller reloads after its change.
    func dropReloadsInFlight() {
        generation += 1
    }

    /// Reads the refs and the commits of a project of one repository; a plain folder has none.
    private func reloadRepository(of project: any GitLogProject, generation current: Int) async {
        guard project.repository.isGit else {
            refs = []
            loaded = []
            merged = MergedBranches()
            error = nil
            return
        }
        let root = project.project.root
        let git = project.gitClient
        // It does not throw: an error leaves no branch merged rather than failing the log.
        async let mergedRead = Self.mergedBranches(in: root, git: git)
        do {
            let hasCommits = try await git.hasCommits(in: root)
            guard current == generation else { return }
            self.hasCommits = hasCommits
            guard hasCommits else {
                refs = []
                loaded = []
                merged = MergedBranches()
                return
            }
            let gitState = project.gitState
            async let defaultBranchRead: Void = gitState.refreshDefaultBranch()
            let refs = try await git.refs(in: root)
            let wanted = filters.gitSide
            var query = Self.query(for: wanted, now: Date(), limit: readLimit)
            // A branch deleted outside the app must not take the commits of the others with it.
            let held = Self.held(wanted.branches.map(\.ref), in: refs)
            if !held.isEmpty { query.scope = .revisions(held) }
            let log = try await git.log(query, in: root)
            let remotes = try await services.details.remotes(in: root)
            if userName == nil { userName = try await services.details.userName(in: root) }
            await defaultBranchRead
            let merged = await mergedRead
            // Re-check after await: a newer reload may have started meanwhile.
            guard current == generation else { return }
            project.gitState.pruneFavourites(keeping: refs)
            self.refs = refs
            self.remotes = remotes
            self.merged = merged
            loaded = log
            isTruncated = log.count >= readLimit
            if wanted == LogFilters() { authors = Self.authors(of: log) }
            error = nil
        } catch {
            guard current == generation else { return }
            self.error = ErrorText.of(error)
        }
    }

    /// The revisions of `names` that the repository still has: its refs and HEAD, which no ref list names.
    package static func held(_ names: [String], in refs: [BranchRef]) -> [String] {
        names.filter { name in name == LogBranch.head || refs.contains { $0.name == name } }
    }

    /// Reads the local branches merged into HEAD or their upstream; none when git fails, which is logged.
    static func mergedBranches(in repository: URL, git: any GitClient) async -> MergedBranches {
        do {
            return try await git.mergedBranches(in: repository)
        } catch is CancellationError {
            return MergedBranches()
        } catch {
            gitLog.error("Merged branches unreadable", error: error)
            return MergedBranches()
        }
    }

    /// The `git log` query for the filters git applies, reading at most `limit` commits.
    package static func query(
        for filters: LogFilters,
        now: Date,
        calendar: Calendar = .current,
        limit: Int = limit
    ) -> LogQuery {
        let bounds = filters.date?.bounds(now: now, calendar: calendar)
        return LogQuery(
            scope: filters.branches.isEmpty ? .all : .revisions(filters.branches.map(\.ref)),
            author: filters.author,
            since: bounds?.since,
            until: bounds?.until,
            paths: filters.paths,
            limit: limit
        )
    }

    /// Authors by number of commits, then by name.
    package static func authors(of commits: [Commit]) -> [AuthorCount] {
        Dictionary(grouping: commits, by: \.author)
            .map { AuthorCount(name: $0.key, commits: $0.value.count) }
            .sorted { $0.commits != $1.commits ? $0.commits > $1.commits : $0.name < $1.name }
    }

    /// Commits whose subject, author or hash start matches `text`.
    package static func matching(_ commits: [Commit], text: String) -> [Commit] {
        let needle = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return commits }
        return commits.filter {
            $0.hash.hasPrefix(needle) || $0.subject.lowercased().contains(needle)
                || $0.author.lowercased().contains(needle)
        }
    }

    /// Shows the loaded commits of the chosen projects that match the text; the graph draws lines only while
    /// they come from one repository, as lines between the commits of two say nothing.
    ///
    /// - Parameter delay: How long to wait before reading the files of a commit the text selected:
    ///   while the text is typed, a key that comes sooner selects another and nothing is read.
    private func applyText(readFilesAfter delay: Duration = .zero) {
        commits = Self.matching(Self.inProjects(loaded, filters.projects), text: filters.text)
        let repositories = Set(commits.map(\.project))
        graph = filters.cutsHistory || repositories.count > 1 ? [] : CommitGraph.layout(commits)
        if let wanted = revealing, let commit = commits.first(where: wanted.matches) {
            revealing = nil
            select(commit.hash, project: commit.project, readFilesAfter: .zero)
            revealCount += 1
        } else if selected == nil {
            select(commits.first?.hash, project: commits.first?.project, readFilesAfter: delay)
        }
    }

    /// The commits of `projects`; all of them while it is empty.
    package static func inProjects(_ commits: [Commit], _ projects: Set<String>) -> [Commit] {
        guard !projects.isEmpty else { return commits }
        return commits.filter { $0.project.map(projects.contains) ?? true }
    }

    /// Selects a commit and reads its files; in a folder of several repositories, the first shown with that hash.
    package func select(_ hash: String?) {
        select(hash, project: commits.first { $0.hash == hash }?.project, readFilesAfter: .zero)
    }

    /// Selects a commit of the log and reads its files.
    package func select(_ commit: Commit) {
        select(commit.hash, project: commit.project, readFilesAfter: .zero)
    }

    /// Selects a commit by its hash or the start of it, though the filters hide it or it is older than the
    /// commits read: the filters are cleared and the log is read further back until it has the commit.
    ///
    /// The selection comes once the commit is read; a commit not in the history, or more than
    /// ``revealLimit`` commits back, leaves the log as read.
    ///
    /// - Parameters:
    ///   - hash: The hash or its start, as `git log` shows it.
    ///   - name: The project of a folder of several the commit is in; `nil` for any.
    package func reveal(_ hash: String, in name: String? = nil) {
        let wanted = CommitPick(hash: hash.lowercased(), project: name)
        guard !wanted.hash.isEmpty else { return }
        if let commit = commits.first(where: wanted.matches) {
            select(commit)
            revealCount += 1
            return
        }
        revealing = wanted
        // Filters git applies read the log again by themselves; the text and the projects only show what is read.
        let readsAgain = filters.gitSide != LogFilters()
        filters = LogFilters()
        guard revealing != nil, !readsAgain else { return }
        Task { await reload() }
    }

    private func select(_ hash: String?, project name: String?, readFilesAfter delay: Duration) {
        let unread = hash != nil && selectedFiles.isEmpty && selectedParents.isEmpty
        guard hash != selectedHash || name != selectedProject || unread else { return }
        selectedHash = hash
        selectedProject = name
        selectedFiles = []
        selectedParents = []
        selectedBody = ""
        selectedBranches = []
        selectionGeneration += 1
        // Stops git reading what belongs to the commit selected before.
        selectionTask?.cancel()
        rereadTask?.cancel()
        guard let hash else { return }
        let current = selectionGeneration
        selectionTask = Task {
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            // Each part shows as soon as it is read: the branches of an old commit take longest.
            async let files: Void = showFiles(of: hash, in: name, selection: current)
            async let body: Void = showBody(of: hash, in: name, selection: current)
            async let branches: Void = showBranches(of: hash, in: name, selection: current)
            _ = await (files, body, branches)
        }
    }

    /// Reads the message and the branches of the selected commit again, unless another commit was selected
    /// since `selection`, which reads them itself.
    private func rereadSelection(since selection: Int) {
        guard let hash = selectedHash, selection == selectionGeneration else { return }
        let name = selectedProject
        rereadTask?.cancel()
        rereadTask = Task {
            async let body: Void = showBody(of: hash, in: name, selection: selection)
            async let branches: Void = showBranches(of: hash, in: name, selection: selection)
            _ = await (body, branches)
        }
    }

    private func showFiles(of hash: String, in name: String?, selection: Int) async {
        let isMerge = (commits.first { $0.hash == hash && $0.project == name }?.parents.count ?? 0) > 1
        if isMerge, let merge = await loadMergeFiles(of: hash, in: name) {
            guard selection == selectionGeneration, !Task.isCancelled else { return }
            selectedFiles = merge.own
            selectedParents = merge.parents
            return
        }
        let files = await loadFiles(of: hash, in: name)
        // Re-check after await, here and below: another commit may have been selected meanwhile.
        guard selection == selectionGeneration, !Task.isCancelled else { return }
        selectedFiles = files
    }

    /// The files of the merge commit `hash` and its parents' groups, their paths from the window's folder; `nil`
    /// when git gave no groups, and the merge shows against its first parent as any commit does.
    private func loadMergeFiles(of hash: String, in name: String?) async
        -> (own: [GitFileEntry], parents: [MergeParentFiles])?
    {
        let prefix = self.prefix(of: name)
        let changes = await read("Files of a merge commit", in: name) { try await $0.mergeChanges(of: hash, in: $1) }
        guard let changes, !changes.parents.isEmpty else { return nil }
        let entries = { (files: [FileChange]) in files.map { GitFileEntry(change: $0, prefix: prefix) } }
        let parents = changes.parents.map {
            MergeParentFiles(hash: $0.hash, subject: $0.subject, files: entries($0.files))
        }
        return (entries(changes.own), parents)
    }

    private func showBody(of hash: String, in name: String?, selection: Int) async {
        let body = await read("Message of a commit", in: name) { try await $0.commitMessage(of: hash, in: $1) }
        guard selection == selectionGeneration, !Task.isCancelled else { return }
        selectedBody = body.map(GitParser.commitBody(of:)) ?? ""
    }

    private func showBranches(of hash: String, in name: String?, selection: Int) async {
        let branches = await read("Branches of a commit", in: name) {
            try await $0.branches(containing: hash, in: $1)
        }
        guard selection == selectionGeneration, !Task.isCancelled else { return }
        selectedBranches = Self.ordered(branches ?? [], defaultBranch: store(of: name)?.gitState.defaultBranch)
    }

    /// Runs a read of the details on the repository of the project `name`; `nil` when the project is gone, the
    /// read was cancelled or git failed, which is logged.
    private func read<Value: Sendable>(
        _ what: String,
        in name: String?,
        _ body: @Sendable (any GitDetails, URL) async throws -> Value
    ) async -> Value? {
        guard let folder = project?.repositoryFolder(of: name) else { return nil }
        do {
            return try await body(services.details, folder)
        } catch is CancellationError {
            return nil
        } catch {
            gitLog.error("\(what) unreadable", error: error)
            return nil
        }
    }

    /// `branches` with `HEAD` and then `defaultBranch` first, the rest in git's order.
    package static func ordered(_ branches: [String], defaultBranch: String?) -> [String] {
        let first = ["HEAD", defaultBranch].compactMap(\.self).filter(branches.contains)
        return first + branches.filter { !first.contains($0) }
    }

    /// The files of a commit, their paths from the window's folder: behind the project's folder in a folder of
    /// several.
    private func loadFiles(of hash: String, in name: String?) async -> [GitFileEntry] {
        guard let project, let folder = project.repositoryFolder(of: name) else { return [] }
        let prefix = self.prefix(of: name)
        do {
            return try await project.gitClient.changedFiles(.commit(hash), in: folder)
                .map { GitFileEntry(change: $0, prefix: prefix) }
        } catch is CancellationError {
            return []
        } catch {
            gitLog.error("Files of a commit unreadable", error: error)
            return []
        }
    }

    /// Reads the tracked files once, for the Paths filter; those of every project, behind its folder, in a
    /// folder of several.
    package func loadTrackedFiles() async {
        guard trackedFiles == nil, let project else { return }
        do {
            guard isMultiRepo else {
                trackedFiles = try await services.details.trackedFiles(in: project.project.root).sorted()
                return
            }
            var files: [String] = []
            for repository in projects {
                files += try await services.details.trackedFiles(in: repository.folder).map { repository.prefix + $0 }
            }
            trackedFiles = files.sorted()
        } catch {
            gitLog.error("Tracked files unreadable", error: error)
            trackedFiles = []
        }
    }

    /// Clears every filter.
    package func clearFilters() {
        filters = LogFilters()
    }

    // MARK: - Merge or rebase in progress

    /// How the stop bar ends a merge or rebase stopped in the main checkout.
    package enum OperationEnd: Sendable, Hashable {
        case abort
        case skip
        case `continue`
    }

    /// What Abort or Skip of `operation` asks first: the question naming the files changed since the stop that it
    /// loses besides the resolutions, answered with the stop to end.
    ///
    /// The bar's buttons wait while the files are counted.
    /// - Returns: The question; `.drop` while Abort, Skip or Continue runs or another count is read, and when the
    ///   stop changed while counted.
    package func stopQuestion(
        _ exit: OperationExit,
        of operation: GitOperation
    ) async -> AskFirstReading<GitOperation> {
        guard !isFinishingOperation else { return .drop }
        isFinishingOperation = true
        let changes = await changesSinceStop(operation)
        isFinishingOperation = false
        // Re-check after await: the stop may have moved on, or ended, while counted.
        guard project?.mainStop?.operation.isSameStop(as: operation) == true else { return .drop }
        return .ask(StopQuestion(exit: exit, operation: operation, changes: changes), operation)
    }

    /// Runs the bar's Abort, Skip or Continue of `operation`, with its buttons waiting.
    ///
    /// The buttons wait from the call on, before git starts.
    /// - Returns: The work; `nil` when it did not start, as while another one runs.
    @discardableResult
    package func finishOperation(_ end: OperationEnd, of operation: GitOperation) -> Task<Void, Never>? {
        guard !isFinishingOperation else { return nil }
        isFinishingOperation = true
        return Task {
            switch end {
            case .abort: await abortOperation(operation)
            case .skip: await skipOperation(operation)
            case .continue: await continueOperation(operation)
            }
            isFinishingOperation = false
        }
    }

    /// The store of the repository `operation` stopped in: a project's of a folder of several, else the
    /// project's own, whose git then tells the stop changed since it was shown.
    private func repository(of operation: GitOperation) -> ProjectStore? {
        guard let stop = project?.mainStop, stop.operation.isSameStop(as: operation) else { return store(of: nil) }
        return stop.store
    }

    /// Counts the files of the main checkout changed since the stop that Abort loses besides the resolutions;
    /// `nil` when git could not.
    package func changesSinceStop(_ operation: GitOperation) async -> Int? {
        guard let stopped = repository(of: operation) else { return 0 }
        return await stopped.gitState.changesSinceStop(operation, in: stopped.main)
    }

    /// Undoes the merge or rebase stopped in the main checkout, after the user confirmed it; a refusal
    /// shows as the project's notice, as the panel has no place of its own for it.
    package func abortOperation(_ operation: GitOperation) async {
        guard project != nil, let stopped = repository(of: operation) else { return }
        if let failure = await stopped.gitState.abortOperation(operation, in: stopped.main) {
            show(
                gitLogNotice: .failure(
                    title: "\(OperationText.capitalized(operation.kind.noun)) not aborted",
                    detail: failure
                )
            )
        }
        await reload()
    }

    /// Finishes the merge stopped in the main checkout, or replays the rest of its rebase; a refusal
    /// shows as the project's notice.
    package func continueOperation(_ operation: GitOperation) async {
        guard project != nil, let stopped = repository(of: operation) else { return }
        if let failure = await stopped.gitState.continueOperation(operation, in: stopped.main) {
            show(
                gitLogNotice: .failure(
                    title: operation.isRebase
                        ? "Rebase not continued" : "\(OperationText.capitalized(operation.kind.noun)) not finished",
                    detail: failure
                )
            )
        }
        await reload()
    }

    /// Leaves out the commit the rebase stopped in the main checkout is replaying, after the user confirmed
    /// it; a refusal shows as the project's notice.
    package func skipOperation(_ operation: GitOperation) async {
        guard project != nil, let stopped = repository(of: operation) else { return }
        if let failure = await stopped.gitState.skipOperation(operation, in: stopped.main) {
            show(gitLogNotice: .failure(title: "Rebase not skipped", detail: failure))
        }
        await reload()
    }
}

/// The commit ``GitLogStore/reveal(_:in:)`` looks for.
private struct CommitPick {
    /// The hash or its start, lowercased.
    var hash: String
    /// The project of a folder of several; `nil` for any.
    var project: String?

    func matches(_ commit: Commit) -> Bool {
        commit.hash.hasPrefix(hash) && (project == nil || commit.project == project)
    }
}
