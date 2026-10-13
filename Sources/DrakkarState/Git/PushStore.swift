import DrakkarCore
import DrakkarServices
import Foundation
import Observation

/// How Update project brings the upstream in; the last choice is offered again.
package enum UpdateMode: Sendable, Hashable, CaseIterable {
    case merge
    case rebase

    var pullMode: PullMode {
        self == .merge ? .merge : .rebase
    }
}

/// What a finished git action reports in the notice at the bottom right.
package struct GitActionReport: Sendable, Hashable {
    package var title: String
    package var detail: String
    /// True when the Git log has the commits that came in: the notice offers View commits.
    package var showsCommits = false

    package init(title: String, detail: String, showsCommits: Bool = false) {
        self.title = title
        self.detail = detail
        self.showsCommits = showsCommits
    }
}

/// Push… ⇧⌘K: the commits that leave the branch, and what to do when the remote turns them down.
@Observable
package final class PushStore {
    /// Where the window is in its work.
    package enum Phase: Sendable, Hashable {
        case loading
        /// The outgoing commits are listed.
        case ready
        case pushing
        /// The remote has commits the branch lacks; they are listed in ``incoming``.
        case rejected
        case updating
    }

    package let project: ProjectStore
    package private(set) var phase = Phase.loading
    /// The local branch, `nil` when HEAD is detached.
    package private(set) var branch: String?
    /// The remote branch: the upstream, or the same name on the first remote.
    package private(set) var target: String?
    /// Commits the remote does not have yet, newest first.
    package private(set) var outgoing: [Commit] = []
    /// Files of each outgoing commit, by hash.
    package private(set) var files: [String: [GitFileEntry]] = [:]
    package private(set) var selectedHash: String?
    /// Commits the remote got meanwhile, after a rejected push.
    package private(set) var incoming: [Commit] = []
    package var updateMode: UpdateMode
    /// Overwrites the remote branch, after an amend of a pushed commit.
    package let force: Bool
    /// Why the window cannot push, or why the last try failed.
    package private(set) var error: String?

    @ObservationIgnored private var hasUpstream = false
    @ObservationIgnored private var remote = "origin"

    private static let outgoingLimit = 500

    /// Creates the window's model; ``load()`` fills it.
    package init(project: ProjectStore, force: Bool = false, updateMode: UpdateMode = .merge) {
        self.project = project
        self.force = force
        self.updateMode = updateMode
    }

    /// Files of all outgoing commits together, each path once.
    package var allFiles: [GitFileEntry] {
        var seen: [String: GitFileEntry] = [:]
        var order: [String] = []
        for commit in outgoing {
            for file in files[commit.hash] ?? [] {
                if var known = seen[file.path] {
                    known.additions = (known.additions ?? 0) + (file.additions ?? 0)
                    known.deletions = (known.deletions ?? 0) + (file.deletions ?? 0)
                    seen[file.path] = known
                } else {
                    seen[file.path] = file
                    order.append(file.path)
                }
            }
        }
        return order.compactMap { seen[$0] }
    }

    /// True when Push can run.
    package var canPush: Bool {
        phase == .ready && branch != nil && target != nil && (!outgoing.isEmpty || force)
    }

    /// Reads the branch, its target on the remote and the commits that would go there.
    package func load() async {
        let root = project.project.root
        let git = project.services.git
        do {
            let status = try await git.status(in: root)
            guard let branch = status.branch else {
                error = "HEAD is detached: check out a branch to push."
                phase = .ready
                return
            }
            self.branch = branch
            let refs = try await git.refs(in: root)
            if let upstream = status.upstream {
                hasUpstream = true
                remote = GitText.splitUpstream(upstream).remote
                target = upstream
            } else if let first = refs.first(where: { $0.kind == .remote }) {
                remote = GitText.splitUpstream(first.name).remote
                target = "\(remote)/\(branch)"
            } else {
                error = "There is no remote to push to. Add one with git remote add."
                phase = .ready
                return
            }
            let range: [String] = hasUpstream ? ["\(target ?? "")..HEAD"] : ["HEAD", "--not", "--remotes"]
            outgoing = try await git.log(LogQuery(scope: .revisions(range), limit: Self.outgoingLimit), in: root)
            for commit in outgoing {
                files[commit.hash] = try await git.diff(.commit(commit.hash), paths: [], contextLines: 0, in: root)
                    .map(GitFileEntry.init(diff:))
            }
            selectedHash = outgoing.first?.hash
            if outgoing.isEmpty, !force { error = "Nothing to push: \(target ?? "the remote") has every commit." }
        } catch {
            self.error = ProjectStore.message(of: error)
        }
        phase = .ready
    }

    /// Shows the files of an outgoing commit.
    package func select(_ hash: String) {
        selectedHash = hash
    }

    /// Pushes; a rejection lists the incoming commits instead of finishing.
    ///
    /// - Returns: The notice to show when the push went through, `nil` otherwise.
    package func push() async -> GitActionReport? {
        guard canPush, let branch else { return nil }
        phase = .pushing
        error = nil
        do {
            try await sendBranch(branch)
        } catch GitError.pushRejected(.needsUpdate) {
            await loadIncoming()
            return nil
        } catch {
            self.error = Self.pushMessage(error)
            phase = .ready
            return nil
        }
        await project.refreshGit()
        return GitActionReport(
            title: "Pushed \(branch) to \(target ?? remote)",
            detail: force
                ? "Forced · \(GitText.count(outgoing.count, "commit"))" : GitText.count(outgoing.count, "commit")
        )
    }

    /// Brings the upstream in the way Update project does, then pushes when `andPush` is set.
    ///
    /// - Returns: The notice to show, `nil` when it failed and ``error`` says why.
    package func update(andPush: Bool) async -> GitActionReport? {
        guard phase == .rejected, let branch else { return nil }
        phase = .updating
        error = nil
        let root = project.project.root
        do {
            try await project.services.git.pull(updateMode.pullMode, in: root)
        } catch {
            self.error = ProjectStore.message(of: error)
            phase = .rejected
            return nil
        }
        let how = updateMode == .merge ? "Merged" : "Rebased"
        guard andPush else {
            await project.refreshGit()
            return GitActionReport(
                title: "Updated \(branch): \(GitText.count(incoming.count, "commit"))",
                detail: updateMode == .merge ? "Merged \(target ?? "")" : "Rebased onto \(target ?? "")",
                showsCommits: true
            )
        }
        do {
            let sent = try await project.services.git.log(
                LogQuery(scope: .revisions(["\(target ?? "")..HEAD"]), limit: Self.outgoingLimit),
                in: root
            )
            try await sendBranch(branch)
            await project.refreshGit()
            return GitActionReport(
                title: "Updated and pushed \(branch)",
                detail: "\(how) · pushed \(GitText.count(sent.count, "commit"))",
                showsCommits: true
            )
        } catch {
            self.error = Self.pushMessage(error)
            phase = .rejected
            await project.refreshGit()
            return nil
        }
    }

    private func sendBranch(_ branch: String) async throws {
        let remoteBranch = target.map { GitText.splitUpstream($0).branch }
        try await project.services.git.push(
            PushRequest(
                remote: remote,
                branch: branch,
                remoteBranch: remoteBranch,
                setUpstream: !hasUpstream,
                forceWithLease: force
            ),
            in: project.project.root
        )
    }

    private func loadIncoming() async {
        let root = project.project.root
        let git = project.services.git
        do {
            try await git.fetch(in: root)
            incoming = try await git.log(
                LogQuery(scope: .revisions(["HEAD..\(target ?? "")"]), limit: Self.outgoingLimit),
                in: root
            )
        } catch {
            self.error = ProjectStore.message(of: error)
        }
        phase = .rejected
    }

    private static func pushMessage(_ error: any Error) -> String {
        switch error {
        case GitError.pushRejected(.staleLease):
            "The remote branch moved since the last fetch; nothing was pushed. Update first."
        case GitError.pushRejected(.remote(let reason)):
            "The remote refused the push: \(reason)"
        case GitError.pushRejected(.needsUpdate):
            "The remote has commits this branch doesn’t have; nothing was pushed."
        default:
            ProjectStore.message(of: error)
        }
    }
}
