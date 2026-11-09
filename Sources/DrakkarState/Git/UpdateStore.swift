import DrakkarCore
import DrakkarServices
import Foundation
import Observation

/// Update project ⌥⌘T: brings the upstream into the main checkout's branch by merge or rebase.
@Observable
package final class UpdateStore {
    /// Where the window is in its work.
    package enum Phase: Sendable, Hashable {
        /// Fetching, so the counts are current.
        case loading
        case ready
        case updating
    }

    package let project: ProjectStore
    package private(set) var phase = Phase.loading
    package private(set) var branch: String?
    package private(set) var upstream: String?
    /// Commits the upstream has that the branch lacks.
    package private(set) var behind = 0
    /// Commits of the branch the upstream lacks.
    package private(set) var ahead = 0
    /// Changed tracked files, stashed for the update and put back; untracked ones stay put and do not count.
    package private(set) var uncommitted = 0
    package var mode: UpdateMode
    /// Why the update cannot run, or why it failed.
    package private(set) var error: String?
    /// The merge or rebase stopped halfway in the main checkout: git cannot update a branch in the middle
    /// of one, so Update waits until it is finished or aborted.
    package private(set) var operation: GitOperation?

    private static let incomingLimit = 500

    /// Creates the window's model; ``load()`` fetches and fills it.
    package init(project: ProjectStore, details: any GitDetails, mode: UpdateMode = .merge) {
        self.project = project
        self.details = details
        self.mode = mode
    }

    @ObservationIgnored private let details: any GitDetails

    /// True when Update can run.
    package var canUpdate: Bool {
        phase == .ready && upstream != nil && operation == nil
    }

    /// Fetches, then reads how far the branch and its upstream went apart.
    package func load() async {
        let root = project.project.root
        let git = project.services.git
        do {
            try await project.services.fetcher.fetch(root)
        } catch {
            // Offline still lets the user merge what the last fetch brought.
            self.error = "Fetch failed: \(ProjectStore.message(of: error))"
        }
        do {
            let status = try await git.status(in: root)
            let operation = try await git.operationInProgress(in: root)
            self.operation = operation
            branch = status.branch
            // A gone upstream has no commits to compare with or pull: the window offers no update.
            upstream = status.existingUpstream
            behind = status.behind
            ahead = status.ahead
            uncommitted = status.stashablePaths.count
            if status.branch == nil, let rebased = operation?.branch {
                // A rebase runs on a detached HEAD; the branch it rebases is the one the window is about.
                try await readCounts(of: rebased)
            }
            // While a merge or rebase waits, the window says to finish or abort it first; nothing else matters.
            guard operation == nil else {
                phase = .ready
                return
            }
            if status.branch == nil {
                error = "HEAD is detached: check out a branch to update it."
            } else if let gone = status.upstream, status.isUpstreamGone {
                error = "\(gone), the upstream of \(status.branch ?? "the branch"), is gone from the remote."
            } else if status.upstream == nil {
                error = "\(status.branch ?? "The branch") has no upstream branch to update from."
            }
        } catch {
            self.error = ProjectStore.message(of: error)
        }
        phase = .ready
    }

    /// Reads the upstream of the local `name` and how far the two went apart.
    private func readCounts(of name: String) async throws {
        let root = project.project.root
        let git = project.services.git
        branch = name
        let refs = try await git.refs(in: root)
        guard let upstream = refs.first(where: { $0.kind == .local && $0.name == name })?.upstream,
            refs.contains(where: { $0.kind == .remote && $0.name == upstream })
        else { return }
        self.upstream = upstream
        behind = try await git.commitCount("\(name)..\(upstream)", in: root)
        ahead = try await git.commitCount("\(upstream)..\(name)", in: root)
    }

    /// Pulls with the chosen mode and autostash.
    ///
    /// - Returns: The notice to show, `nil` when it failed and ``error`` says why; changes that clash with
    ///   the update stay in stash, and the notice says so.
    package func update() async -> GitActionReport? {
        guard canUpdate, let upstream else { return nil }
        let branch = self.branch ?? "HEAD"
        phase = .updating
        error = nil
        let root = project.project.root
        let git = project.services.git
        let incoming: [Commit]
        do {
            incoming = try await git.log(
                LogQuery(scope: .revisions(["HEAD..\(upstream)"]), limit: Self.incomingLimit),
                in: root
            )
            if incoming.isEmpty {
                phase = .ready
                await project.refreshGit()
                return GitActionReport(title: "\(branch) is up to date", detail: "Nothing new on \(upstream)")
            }
            let paths = try await details.numstat(from: "HEAD", to: upstream, in: root)
            let restore = try await git.pull(mode.pullMode, from: nil, in: root)
            await project.refreshGit()
            phase = .ready
            let done = mode == .merge ? "Merged \(upstream)" : "Rebased onto \(upstream)"
            if case .keptInStash(let stash) = restore {
                // The branch moved, but the uncommitted changes are not back: that is no plain "Updated".
                return GitActionReport.keptInStash(stash, updated: branch)
            }
            return GitActionReport(
                title:
                    "Updated \(branch): \(GitText.count(incoming.count, "commit")), \(GitText.count(paths.count, "file"))",
                detail: done,
                showsCommits: true
            )
        } catch {
            self.error = ProjectStore.message(of: error)
            phase = .ready
            await project.refreshGit()
            return nil
        }
    }
}
