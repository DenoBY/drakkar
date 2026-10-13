import DrakkarCore
import DrakkarServices
import Foundation
import Observation
import os

/// Logger of the Git screens' stores.
let gitLog = Logger(subsystem: "dev.drakkar", category: "git")

/// Whether every file of a group is in the commit.
package enum GroupCheck: Sendable, Hashable {
    case all
    case some
    case none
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

    package let project: ProjectStore
    /// The copy committed in: the main checkout or a workspace.
    package private(set) var copy: WorkspaceModel
    package private(set) var phase = Phase.loading
    /// Tracked files with changes: CHANGES.
    package private(set) var changes: [GitFileEntry] = []
    /// Files git does not track yet: UNVERSIONED.
    package private(set) var unversioned: [GitFileEntry] = []
    /// Paths left out of the commit.
    package private(set) var unchecked: Set<String> = []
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
        (changes + unversioned).filter { !unchecked.contains($0.path) }
    }

    /// Lines added by the files in the commit.
    package var includedAdditions: Int { included.reduce(0) { $0 + ($1.additions ?? 0) } }
    /// Lines removed by the files in the commit.
    package var includedDeletions: Int { included.reduce(0) { $0 + ($1.deletions ?? 0) } }

    /// The selected file.
    package var selected: GitFileEntry? {
        (changes + unversioned).first { $0.path == selectedPath }
    }

    /// True when Commit can run: a message, and files or an amended message.
    package var canCommit: Bool {
        phase == .ready && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!included.isEmpty || isAmending)
    }

    /// How many files of a group are checked.
    package func check(ofUnversioned group: Bool) -> GroupCheck {
        let files = group ? unversioned : changes
        let checked = files.count { !unchecked.contains($0.path) }
        if checked == 0 { return .none }
        return checked == files.count ? .all : .some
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
            if let name = request.name {
                pending = name
            } else {
                pending = await project.suggestedWorkspaceName()
            }
        }
        // Re-check after await: another copy may have been picked meanwhile.
        guard copy === self.copy else { return }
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
        pendingWorkspace = pending
        unchecked = checkEverything ? [] : Set(unversioned.map(\.path))
        selectedPath = nil
        selectedDiff = nil
        selectedLines = nil
        phase = .ready
        if let first = (changes + unversioned).first { select(first.path) }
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
    }

    private func snapshot(of root: URL) async throws -> Snapshot {
        let git = project.services.git
        var read = Snapshot()
        let status = try await git.status(in: root)
        let stats = try await git.numstat(.workingTree, paths: [], in: root)
        let split = Self.entries(from: status.changes, stats: stats)
        read.changes = split.tracked
        read.unversioned = await counted(split.untracked, in: root)
        read.isFirstCommit = status.head == nil
        read.upstream = status.upstream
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

    /// Puts a file in the commit or leaves it out.
    package func toggle(_ path: String) {
        if unchecked.contains(path) { unchecked.remove(path) } else { unchecked.insert(path) }
    }

    /// Checks every file of a group, or unchecks all when every one is checked.
    package func toggleGroup(unversioned group: Bool) {
        let paths = (group ? unversioned : changes).map(\.path)
        if check(ofUnversioned: group) == .all {
            unchecked.formUnion(paths)
        } else {
            unchecked.subtract(paths)
        }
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

    // MARK: - Commit

    /// Commits the checked files; returns false and sets ``error`` when git refuses.
    package func commit() async -> Bool {
        guard canCommit else { return false }
        phase = .committing
        error = nil
        let paths = included.flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) }
        do {
            _ = try await project.services.git.commit(
                message: message,
                paths: paths,
                amend: isAmending,
                in: copy.path
            )
        } catch {
            self.error = ProjectStore.message(of: error)
            phase = .ready
            return false
        }
        await project.refreshGit()
        phase = .ready
        return true
    }
}
