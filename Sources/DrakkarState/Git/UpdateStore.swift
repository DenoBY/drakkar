import DrakkarModel
import DrakkarServices
import Foundation
import Observation

@MainActor
package protocol UpdateProject: GitWindowProject, GitActivityProject {
    var mainName: String { get }
    var gitFetcher: RepositoryFetcher { get }
}

extension ProjectStore: UpdateProject {}

/// Update project ⌥⌘T: brings the upstream into the main checkout's branch by merge or rebase.
@Observable
package final class UpdateStore {
    /// Where the window is in its work.
    package enum Phase: Sendable, Hashable {
        /// Reading the branch from the disk.
        case loading
        case ready
        case updating
    }

    /// What ⌥⌘T does once the fetch is done and the counts are read.
    package enum Start: Sendable, Hashable {
        /// No commits of the branch's own, or none incoming: it moves to the upstream at once, with no window.
        case fastForward
        /// Commits on both sides: Merge or Rebase is the user's to choose.
        case diverged
        /// Update cannot run, as with no upstream or a merge or rebase stopped; ``error`` or ``operation`` says why.
        case cannotUpdate
        /// The fetch failed; ``error`` says why.
        case failed
    }

    /// The project; weak, so a closed project is freed while its window or its update is still kept.
    package private(set) weak var project: (any UpdateProject)?
    package private(set) var phase = Phase.loading
    package private(set) var branch: String?
    package private(set) var upstream: String?
    /// Commits the upstream has that the branch lacks.
    package private(set) var behind = 0
    /// Commits of the branch the upstream lacks.
    package private(set) var ahead = 0
    /// Changed tracked files, stashed and put back when the update meets them; untracked ones stay put and do
    /// not count.
    package private(set) var uncommitted = 0
    package var mode: UpdateMode
    /// Why the update cannot run, or why it failed.
    package private(set) var error: String?
    /// Every line git printed when a failure took more than one, under ``error``.
    package private(set) var errorOutput: [String] = []
    /// The merge or rebase stopped halfway in the main checkout: git cannot update a branch in the middle
    /// of one, so Update waits until it is finished or aborted.
    package private(set) var operation: GitOperation?

    private static let incomingLimit = 500

    /// Creates the model of ⌥⌘T; ``start()`` fetches and reads it, ``load()`` reads it with no fetch.
    package init(project: any UpdateProject, details: any GitDetails, mode: UpdateMode = .merge) {
        self.project = project
        root = project.project.root
        git = project.gitClient
        fetcher = project.gitFetcher
        self.details = details
        self.mode = mode
    }

    @ObservationIgnored private let root: URL
    @ObservationIgnored private let git: any GitClient
    @ObservationIgnored private let fetcher: RepositoryFetcher
    @ObservationIgnored private let details: any GitDetails
    /// True when the last fast-forward met commits of the branch's own.
    @ObservationIgnored private var diverged = false

    /// True when Update can run.
    package var canUpdate: Bool {
        phase == .ready && upstream != nil && operation == nil
    }

    /// Reads how far the branch and its upstream went apart, from what was fetched before: no network.
    package func load() async {
        do {
            try await read()
        } catch {
            self.error = ErrorText.of(error)
        }
        if phase == .loading { phase = .ready }
    }

    /// Reads the branch, fetches, and reads the counts again to tell whether there is anything to choose.
    ///
    /// A branch that cannot update (no upstream, a merge or rebase stopped) is told with no fetch; a fetch that fails
    /// stops here.
    package func start() async -> Start {
        await load()
        guard canUpdate, error == nil else { return .cannotUpdate }
        phase = .loading
        do {
            try await fetcher.fetch(root)
        } catch {
            _ = failed(with: "Fetch failed: \(ErrorText.of(error))")
            return .failed
        }
        await load()
        guard canUpdate, error == nil else { return .cannotUpdate }
        return ahead > 0 && behind > 0 ? .diverged : .fastForward
    }

    /// Reads the branch, its upstream, the counts and why Update cannot run.
    private func read() async throws {
        error = nil
        let status = try await git.status(in: root)
        // Kept before the stop is read: a read of it that fails, as over a server's link, still names the branch.
        branch = status.branch
        // A gone upstream has no commits to compare with or pull: the window offers no update.
        upstream = status.existingUpstream
        behind = status.behind
        ahead = status.ahead
        uncommitted = status.stashablePaths.count
        let operation = try await git.operationInProgress(in: root, status: status)
        self.operation = operation
        if status.branch == nil, let rebased = operation?.branch {
            // A rebase runs on a detached HEAD; the branch it rebases is the one the window is about.
            try await readCounts(of: rebased)
        }
        // While a merge or rebase waits, the window says to finish or abort it first; nothing else matters.
        guard operation == nil else { return }
        if status.branch == nil {
            error = "HEAD is detached: check out a branch to update it."
        } else if let gone = status.upstream, status.isUpstreamGone {
            error = "\(gone), the upstream of \(status.branch ?? "the branch"), is gone from the remote."
        } else if status.upstream == nil {
            error = "\(status.branch ?? "The branch") has no upstream branch to update from."
        }
    }

    /// Reads the upstream of the local `name` and how far the two went apart.
    private func readCounts(of name: String) async throws {
        branch = name
        let refs = try await git.refs(in: root)
        guard let upstream = refs.first(where: { $0.kind == .local && $0.name == name })?.upstream,
            refs.contains(where: { $0.kind == .remote && $0.name == upstream })
        else { return }
        self.upstream = upstream
        behind = try await git.commitCount("\(name)..\(upstream)", in: root)
        ahead = try await git.commitCount("\(upstream)..\(name)", in: root)
    }

    /// Fetches, then brings the upstream in with the chosen mode; uncommitted changes go into the stash only when
    /// the update meets them.
    ///
    /// A fetch that fails stops the update: it would bring in less than the user expects.
    /// - Returns: The notice to show, `nil` when it failed and ``error`` says why; changes that clash with
    ///   the update stay in stash, and the notice says so.
    package func update() async -> GitActionReport? {
        guard canUpdate else { return nil }
        phase = .updating
        error = nil
        errorOutput = []
        do {
            try await fetcher.fetch(root)
        } catch {
            return failed(with: "Fetch failed: \(ErrorText.of(error))")
        }
        return await bringIn(fastForward: false)
    }

    /// What came of ``fastForward()``.
    package enum FastForward: Sendable, Hashable {
        /// The notice to show: the branch moved, was up to date, or its changes stay in stash.
        case updated(GitActionReport)
        /// The update failed; ``error`` says why.
        case failed
        /// The branch has commits of its own now, as an agent's commit made after ``start()`` read: nothing changed,
        /// and the window offers Merge or Rebase.
        case diverged
    }

    /// Moves the branch forward to the upstream ``start()`` fetched with `merge --ff-only`: no merge commit whatever
    /// `merge.ff` says, and nothing replayed, as git refuses a branch that went its own way meanwhile.
    package func fastForward() async -> FastForward {
        guard canUpdate else { return .failed }
        phase = .updating
        error = nil
        errorOutput = []
        return switch await bringIn(fastForward: true) {
        case .some(let report): .updated(report)
        case nil where diverged: .diverged
        case nil: .failed
        }
    }

    /// Brings in what was fetched: the chosen mode, or a fast-forward.
    ///
    /// - Returns: The notice; `nil` when it failed and ``error`` says why, or when a fast-forward met commits of the
    ///   branch's own and ``diverged`` says so.
    private func bringIn(fastForward: Bool) async -> GitActionReport? {
        diverged = false
        do {
            // The fetch may have pruned the upstream, and a merge or rebase may have started meanwhile.
            try await read()
            if let operation { return failed(with: OperationText.sentence(operation)) }
            if let error { return failed(with: error) }
            guard let upstream else { return failed(with: "Nothing to update from") }
            let branch = self.branch ?? "HEAD"
            if fastForward, ahead > 0, behind > 0 { return divergedSince() }
            let incoming = try await git.log(
                LogQuery(scope: .revisions(["HEAD..\(upstream)"]), limit: Self.incomingLimit),
                in: root
            )
            if incoming.isEmpty {
                phase = .ready
                await project?.refreshGit()
                return GitActionReport(title: "\(branch) is up to date", detail: "Nothing new on \(upstream)")
            }
            let paths = fastForward ? [] : try await details.numstat(from: "HEAD", to: upstream, in: root)
            let restore = try await git.update(fastForward ? .fastForward : mode.pullMode, onto: upstream, in: root)
            await project?.refreshGit()
            phase = .ready
            if case .keptInStash(let stash) = restore {
                // The branch moved, but the uncommitted changes are not back: that is no plain "Updated".
                return GitActionReport.keptInStash(stash, updated: branch)
            }
            let commits = plural(incoming.count, "commit")
            if fastForward {
                return GitActionReport(
                    title: "Updated \(branch): \(commits)",
                    detail: "Fast-forwarded to \(upstream)",
                    showsCommits: true
                )
            }
            return GitActionReport(
                title: "Updated \(branch): \(commits), \(plural(paths.count, "file"))",
                detail: mode == .merge ? "Merged \(upstream)" : "Rebased onto \(upstream)",
                showsCommits: true
            )
        } catch GitError.notFastForward where fastForward {
            // A commit came after the read above; git refused, and the counts are read again for the window.
            try? await read()
            await project?.refreshGit()
            return divergedSince()
        } catch {
            errorOutput = ProjectGitState.longFailure(of: error)?.lines ?? []
            let message = failed(with: ErrorText.of(error))
            await project?.refreshGit()
            return message
        }
    }

    /// Ends a fast-forward that met commits of the branch's own, with the window left to choose.
    private func divergedSince() -> GitActionReport? {
        diverged = true
        error = nil
        phase = .ready
        return nil
    }

    /// Ends a failed update with `message` as its ``error``.
    private func failed(with message: String) -> GitActionReport? {
        error = message
        phase = .ready
        return nil
    }
}
