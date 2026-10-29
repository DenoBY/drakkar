import DrakkarCore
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

/// Filters of the Git log; they apply together.
package struct LogFilters: Sendable, Hashable {
    /// A branch, remote branch or tag; `nil` for all of them.
    package var branch: String?
    /// An author name.
    package var author: String?
    package var date: LogDateFilter?
    /// Files and folders (ending with `/`) the commits must touch.
    package var paths: [String] = []
    /// Text in the subject or the start of the hash.
    package var text = ""
    /// Projects of a folder of several repositories whose commits show; empty for all of them.
    package var projects: Set<String> = []
    /// The project whose `branch` the branch tree picked; `nil` for the branch in every project that has it.
    package var branchProject: String?

    package init() {}

    /// True when any filter is set.
    package var isActive: Bool {
        branch != nil || author != nil || date != nil || !paths.isEmpty || !text.isEmpty || !projects.isEmpty
    }

    /// True when the filters drop commits from inside the history, so the graph has gaps.
    package var cutsHistory: Bool {
        author != nil || date != nil || !paths.isEmpty || !text.isEmpty
    }

    /// The filters git applies; the text and the projects are matched here.
    var gitSide: LogFilters {
        var copy = self
        copy.text = ""
        copy.projects = []
        return copy
    }
}

/// An author of the log and how many commits they made.
package struct AuthorCount: Sendable, Hashable {
    package var name: String
    package var commits: Int
}

/// The Git log panel ⌘9: branches, commits with the graph, the files of the selected commit.
@Observable
package final class GitLogStore {
    /// The project; weak, so a closed project is freed while its panel model is still kept.
    package private(set) weak var project: ProjectStore?
    package var filters = LogFilters() {
        didSet {
            guard filters != oldValue else { return }
            if filters.gitSide != oldValue.gitSide {
                Task { await reload() }
            } else {
                applyText(readFilesAfter: Self.typingPause)
            }
        }
    }
    package internal(set) var refs: [BranchRef] = []
    /// Names of the configured remotes, to split remote branch names; of every project in a folder of several.
    package internal(set) var remotes: [String] = []
    /// The commits of HEAD not on its remote yet, for the graph; empty in a folder of several, whose projects
    /// each have their own in ``projects``.
    package internal(set) var unpushed: Set<String> = []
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
    /// Commits in the whole log, for `3 of 9 commits`; `nil` until known.
    package internal(set) var totalCount: Int?
    /// True when the log has more commits than were read.
    package internal(set) var isTruncated = false
    package private(set) var selectedHash: String?
    /// The project of the selected commit in a folder of several repositories.
    package private(set) var selectedProject: String?
    /// Files of the selected commit.
    package private(set) var selectedFiles: [GitFileEntry] = []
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
    /// True while branches are deleted or brought back: another Delete or Undo meanwhile is ignored.
    package internal(set) var isChangingBranches = false

    @ObservationIgnored let services: GitScreenServices
    @ObservationIgnored var loaded: [Commit] = []
    @ObservationIgnored private(set) var generation = 0
    /// Counts selections, so a read for a commit selected before is dropped.
    @ObservationIgnored private var selectionGeneration = 0
    /// Reads the files, the message and the branches of the selected commit.
    @ObservationIgnored private var selectionTask: Task<Void, Never>?
    /// Reads the message and the branches of the selected commit again after a reload.
    @ObservationIgnored private var rereadTask: Task<Void, Never>?

    /// Commits read per query; the log says when there are more.
    package static let limit = 1000

    /// How long typing in the search pauses before the files of the commit it selected are read.
    static let typingPause = Duration.milliseconds(150)

    /// Creates the panel's model; ``reload()`` fills it.
    package init(project: ProjectStore, services: GitScreenServices) {
        self.project = project
        self.services = services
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
    }

    /// Drops the reloads under way: what they read is not applied.
    ///
    /// The caller reloads after its change.
    func dropReloadsInFlight() {
        generation += 1
    }

    /// Reads the refs and the commits of a project of one repository; a plain folder has none.
    private func reloadRepository(of project: ProjectStore, generation current: Int) async {
        guard project.repository.isGit else {
            refs = []
            loaded = []
            unpushed = []
            merged = MergedBranches()
            error = nil
            return
        }
        let root = project.project.root
        let git = project.services.git
        // Neither read throws: an error leaves them empty rather than failing the log.
        async let unpushedRead = git.unpushedHeadCommits(in: root)
        async let mergedRead = Self.mergedBranches(in: root, git: git)
        do {
            let hasCommits = try await git.hasCommits(in: root)
            guard current == generation else { return }
            self.hasCommits = hasCommits
            guard hasCommits else {
                refs = []
                loaded = []
                unpushed = []
                merged = MergedBranches()
                return
            }
            async let defaultBranchRead: Void = project.refreshDefaultBranch()
            let refs = try await git.refs(in: root)
            let wanted = filters.gitSide
            let log = try await git.log(Self.query(for: wanted, now: Date()), in: root)
            let remotes = try await services.details.remotes(in: root)
            if userName == nil { userName = try await services.details.userName(in: root) }
            await defaultBranchRead
            let (unpushed, merged) = await (unpushedRead, mergedRead)
            // Re-check after await: a newer reload may have started meanwhile.
            guard current == generation else { return }
            project.pruneFavourites(keeping: refs)
            self.refs = refs
            self.remotes = remotes
            self.unpushed = unpushed
            self.merged = merged
            loaded = log
            isTruncated = log.count >= Self.limit
            if wanted == LogFilters() {
                totalCount = log.count
                authors = Self.authors(of: log)
            }
            error = nil
        } catch {
            guard current == generation else { return }
            self.error = ProjectStore.message(of: error)
        }
    }

    /// Reads the local branches merged into HEAD or their upstream; none when git fails, which is logged.
    static func mergedBranches(in repository: URL, git: any GitClient) async -> MergedBranches {
        do {
            return try await git.mergedBranches(in: repository)
        } catch is CancellationError {
            return MergedBranches()
        } catch {
            gitLog.error("Merged branches unreadable: \(String(describing: error), privacy: .private)")
            return MergedBranches()
        }
    }

    /// The `git log` query for the filters git applies.
    package static func query(for filters: LogFilters, now: Date, calendar: Calendar = .current) -> LogQuery {
        let bounds = filters.date?.bounds(now: now, calendar: calendar)
        return LogQuery(
            scope: filters.branch.map { .revisions([$0]) } ?? .all,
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
        if filters.cutsHistory || repositories.count > 1 {
            graph = []
        } else {
            // One repository: the single one, or a project of a folder of several.
            let repository = repositories.first ?? nil
            graph = CommitGraph.layout(commits, unpushed: unpushed(of: repository))
        }
        if selected == nil {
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

    private func select(_ hash: String?, project name: String?, readFilesAfter delay: Duration) {
        guard hash != selectedHash || name != selectedProject || (hash != nil && selectedFiles.isEmpty) else {
            return
        }
        selectedHash = hash
        selectedProject = name
        selectedFiles = []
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
        let files = await loadFiles(of: hash, in: name)
        // Re-check after await, here and below: another commit may have been selected meanwhile.
        guard selection == selectionGeneration, !Task.isCancelled else { return }
        selectedFiles = files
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
        selectedBranches = Self.ordered(branches ?? [], defaultBranch: store(of: name)?.defaultBranch)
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
            gitLog.error("\(what, privacy: .public) unreadable: \(String(describing: error), privacy: .private)")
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
            return try await project.services.git.changedFiles(.commit(hash), in: folder)
                .map { change in
                    var entry = GitFileEntry(change: change)
                    entry.path = prefix + entry.path
                    entry.oldPath = entry.oldPath.map { prefix + $0 }
                    return entry
                }
        } catch is CancellationError {
            return []
        } catch {
            gitLog.error("Files of a commit unreadable: \(String(describing: error), privacy: .private)")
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
            gitLog.error("Tracked files unreadable: \(String(describing: error), privacy: .private)")
            trackedFiles = []
        }
    }

    /// Clears every filter.
    package func clearFilters() {
        filters = LogFilters()
    }

    // MARK: - Merge or rebase in progress

    /// Counts the files of the main checkout changed since the stop that Abort loses besides the resolutions.
    package func changesSinceStop(_ operation: GitOperation) async -> Int {
        guard let project else { return 0 }
        return await project.changesSinceStop(operation, in: project.main)
    }

    /// Undoes the merge or rebase stopped in the main checkout, after the user confirmed it; a refusal
    /// shows as the project's notice, as the panel has no place of its own for it.
    package func abortOperation(_ operation: GitOperation) async {
        guard let project else { return }
        if let failure = await project.abortOperation(operation, in: project.main) {
            project.notice = .failure(
                title: operation.isMerge ? "Merge not aborted" : "Rebase not aborted",
                detail: failure
            )
        }
        await reload()
    }

    /// Finishes the merge stopped in the main checkout, or replays the rest of its rebase; a refusal
    /// shows as the project's notice.
    package func continueOperation(_ operation: GitOperation) async {
        guard let project else { return }
        if let failure = await project.continueOperation(operation, in: project.main) {
            project.notice = .failure(
                title: operation.isMerge ? "Merge not finished" : "Rebase not continued",
                detail: failure
            )
        }
        await reload()
    }

    /// Leaves out the commit the rebase stopped in the main checkout is replaying, after the user confirmed
    /// it; a refusal shows as the project's notice.
    package func skipOperation(_ operation: GitOperation) async {
        guard let project else { return }
        if let failure = await project.skipOperation(operation, in: project.main) {
            project.notice = .failure(title: "Rebase not skipped", detail: failure)
        }
        await reload()
    }
}
