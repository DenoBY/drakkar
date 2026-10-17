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

    /// The stash commit that keeps the uncommitted changes an update could not put back: the notice is a
    /// warning that stays until it is closed and offers to copy the commit.
    package var keptStash: String?

    package init(title: String, detail: String, showsCommits: Bool = false, keptStash: String? = nil) {
        self.title = title
        self.detail = detail
        self.showsCommits = showsCommits
        self.keptStash = keptStash
    }

    /// The notice of an update that went through while the uncommitted changes clashed with it and stay
    /// in `stash`; after Update and push, `pushSkipped` says that nothing was pushed.
    static func keptInStash(_ stash: String, updated branch: String, pushSkipped: Bool = false) -> GitActionReport {
        GitActionReport(
            title: "Updated \(branch) · your changes stay in stash \(GitText.short(stash))",
            detail: "They conflict with the update: the clashing files have conflict markers."
                + (pushSkipped ? " Nothing was pushed." : ""),
            showsCommits: true,
            keptStash: stash
        )
    }
}

/// The note under the Push window's title when the push does not go to the branch's upstream:
/// `feature tracks origin/develop; this push goes to origin/feature`.
package struct PushRedirect: Sendable, Hashable {
    package var branch: String
    /// The upstream as git names it, such as `origin/develop`.
    package var upstream: String
    /// Where the push goes, such as `origin/feature`.
    package var destination: String
    /// The push records the destination as the new upstream.
    package var setsUpstream: Bool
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
    /// The copy whose branch is pushed: the main checkout or a workspace.
    package let copy: WorkspaceModel
    package private(set) var phase = Phase.loading
    /// The local branch, `nil` when HEAD is detached.
    package private(set) var branch: String?
    /// The remote branch: the upstream, or the same name on `origin` (else the first remote).
    package private(set) var target: String?
    /// Commits the remote does not have yet, newest first.
    package private(set) var outgoing: [Commit] = []
    /// Files of the outgoing commits shown so far, by hash; read when a commit is selected.
    package private(set) var files: [String: [GitFileEntry]] = [:]
    /// Line counts of everything that leaves, one entry per file.
    package private(set) var totals: [DiffStat] = []
    package private(set) var selectedHash: String?
    /// Commits the remote got meanwhile, after a rejected push.
    package private(set) var incoming: [Commit] = []
    package var updateMode: UpdateMode
    /// Overwrites the remote branch, after an amend of a pushed commit.
    package let force: Bool
    /// Changed files in the copy, stashed around an update after a rejected push.
    package private(set) var uncommittedCount = 0
    /// Why the window cannot push, or why the last try failed.
    package private(set) var error: String?
    /// Set when the branch has an upstream and the push goes elsewhere.
    package private(set) var redirect: PushRedirect?

    /// The branch goes to its upstream: outgoing commits count from it and Update pulls it.
    @ObservationIgnored private var hasUpstream = false
    @ObservationIgnored private var setsUpstream = false
    @ObservationIgnored private var remote = ""
    @ObservationIgnored private var remoteBranch = ""
    /// The remote branch's commit when the window last listed what it would overwrite or bring in; a force
    /// push is refused when it moved since.
    @ObservationIgnored private var leaseTip: String?
    @ObservationIgnored private let details: any GitDetails

    private static let outgoingLimit = 500

    /// Creates the window's model; ``load()`` fills it.
    ///
    /// - Parameters:
    ///   - project: The project pushed from.
    ///   - copy: The copy whose branch is pushed; the main checkout when `nil`.
    ///   - details: Upstream, remote and range reads.
    ///   - force: Pushes with `--force-with-lease`, after an amend of a pushed commit.
    ///   - updateMode: How a rejected push brings the remote's commits in.
    package init(
        project: ProjectStore,
        copy: WorkspaceModel? = nil,
        details: any GitDetails,
        force: Bool = false,
        updateMode: UpdateMode = .merge
    ) {
        self.project = project
        self.copy = copy ?? project.main
        self.details = details
        self.force = force
        self.updateMode = updateMode
    }

    /// Lines added by everything that leaves.
    package var totalAdditions: Int { totals.additionsTotal }
    /// Lines removed by everything that leaves.
    package var totalDeletions: Int { totals.deletionsTotal }

    /// True when Push can run.
    package var canPush: Bool {
        phase == .ready && branch != nil && target != nil && (!outgoing.isEmpty || force)
    }

    /// Reads the branch, its target on the remote and the commits that would go there.
    package func load() async {
        let root = copy.path
        let git = project.services.git
        do {
            let status = try await git.status(in: root)
            guard let branch = status.branch else {
                error = "HEAD is detached: check out a branch to push."
                phase = .ready
                return
            }
            self.branch = branch
            uncommittedCount = status.changes.count
            // A gone upstream has nothing to compare with: the branch goes out as one without.
            let upstream = status.existingUpstream == nil ? nil : try await details.upstream(of: branch, in: root)
            let remotes = try await details.remotes(in: root)
            let config = PushConfig(
                remote: try await details.pushRemote(of: branch, in: root).flatMap { remotes.contains($0) ? $0 : nil },
                mode: PushMode(config: try await details.pushDefault(in: root))
            )
            guard config.mode != .nothing else {
                error =
                    "push.default is nothing: git pushes only what the command names. "
                    + "Push in a terminal with git push <remote> \(branch)."
                phase = .ready
                return
            }
            let accidental = try await isAccidental(upstream, of: branch, root: root)
            guard
                let destination = Self.destination(
                    of: branch,
                    upstream: upstream,
                    isAccidental: accidental,
                    config: config,
                    remotes: remotes
                )
            else {
                error = "There is no remote to push to. Add one with git remote add."
                phase = .ready
                return
            }
            hasUpstream = destination.isUpstream
            setsUpstream = destination.setsUpstream
            remote = destination.remote
            remoteBranch = destination.branch
            target = destination.isUpstream ? status.existingUpstream : "\(destination.remote)/\(destination.branch)"
            if !destination.isUpstream, upstream != nil, let tracked = status.existingUpstream, let target {
                redirect = PushRedirect(
                    branch: branch,
                    upstream: tracked,
                    destination: target,
                    setsUpstream: destination.setsUpstream
                )
            }
            let range: [String] = hasUpstream ? ["\(target ?? "")..HEAD"] : ["HEAD", "--not", "--remotes"]
            outgoing = try await git.log(LogQuery(scope: .revisions(range), limit: Self.outgoingLimit), in: root)
            totals = try await outgoingTotals(root: root)
            leaseTip = try await remoteTip()
            if outgoing.isEmpty, !force { error = "Nothing to push: \(target ?? "the remote") has every commit." }
        } catch {
            self.error = ProjectStore.message(of: error)
        }
        phase = .ready
        if let first = outgoing.first { select(first.hash) }
    }

    /// Where Push sends a branch.
    struct Destination: Hashable {
        var remote: String
        var branch: String
        /// The branch's upstream is the destination, so a plain `git pull` brings in what the remote has.
        var isUpstream: Bool
        /// Records the destination as the upstream: the branch has none, or one proven accidental.
        var setsUpstream: Bool
    }

    /// Which remote branch `push.default` sends a branch to.
    enum PushMode: Hashable {
        /// The branch of its own name: `simple`, git's default, and `current`; `matching` too, which updates
        /// every branch the remote has under the same name, this one among them. Push sends only this branch,
        /// and makes it on the remote when it is not there, as `git push <remote> <branch>` does.
        case ownName
        /// The upstream under whatever name it has: `upstream`, and `tracking`, its old name.
        case upstream
        /// Nowhere unless the command names it: `nothing`.
        case nothing

        /// The mode of the `push.default` value; one git does not know counts as its default.
        init(config value: String?) {
            switch value?.lowercased() {
            case "upstream", "tracking": self = .upstream
            case "nothing": self = .nothing
            default: self = .ownName
            }
        }
    }

    /// What git's config says about pushing a branch.
    struct PushConfig: Hashable {
        /// `branch.<name>.pushRemote`, else `remote.pushDefault`, when it is one of the remotes.
        var remote: String?
        var mode = PushMode.ownName
    }

    /// Picks where `branch` goes, the way `git push` itself would.
    ///
    /// A branch goes to the branch of its own name, as `push.default` `simple`, `current` and `matching` send
    /// it; to an upstream under another name (`hotfix` → `origin/release/1.2`) only with `push.default=upstream`;
    /// nowhere with `push.default=nothing`. A push remote of its own (`branch.<name>.pushRemote`,
    /// `remote.pushDefault`) takes the branch; when it is not the upstream's remote, as in a fork, the upstream
    /// stays for pulls and is never rewritten. The upstream is recorded only where there is none or it is
    /// proven accidental, so a tracking config someone chose stays as it is.
    /// - Parameters:
    ///   - branch: The local branch.
    ///   - upstream: Its upstream, `nil` when it has none or the remote branch is gone.
    ///   - isAccidental: The upstream is the local repository, the remote's default branch or the base the
    ///     branch started from.
    ///   - config: What git's config says about pushing the branch.
    ///   - remotes: The configured remotes.
    /// - Returns: The destination, `nil` when there is no remote at all or `push.default` is `nothing`.
    static func destination(
        of branch: String,
        upstream: UpstreamRef?,
        isAccidental: Bool,
        config: PushConfig,
        remotes: [String]
    ) -> Destination? {
        if config.mode == .nothing { return nil }
        if let pushRemote = config.remote, let upstream, pushRemote != upstream.remote {
            return Destination(remote: pushRemote, branch: branch, isUpstream: false, setsUpstream: false)
        }
        let upstreamRemote = upstream.flatMap { remotes.contains($0.remote) ? $0.remote : nil }
        if let upstream, let upstreamRemote, !isAccidental, upstream.branch == branch || config.mode == .upstream {
            return Destination(remote: upstreamRemote, branch: upstream.branch, isUpstream: true, setsUpstream: false)
        }
        guard let remote = config.remote ?? upstreamRemote ?? GitParser.defaultRemote(remotes) else { return nil }
        return Destination(
            remote: remote,
            branch: branch,
            isUpstream: false,
            setsUpstream: upstream == nil || isAccidental
        )
    }

    /// True when `upstream` is one the branch got without anyone choosing it: the local repository (`.`),
    /// the remote's default branch, or the remote branch it was created from, as `branch.autoSetupMerge`
    /// records for `switch --create feature origin/main`.
    private func isAccidental(_ upstream: UpstreamRef?, of branch: String, root: URL) async throws -> Bool {
        guard let upstream else { return false }
        if upstream.remote == "." { return true }
        if upstream.branch == branch { return false }
        if try await project.services.git.defaultBranch(remote: upstream.remote, in: root) == upstream.branch {
            return true
        }
        let tracking = "\(upstream.remote)/\(upstream.branch)"
        let start = try await details.createdFrom(branch, in: root)
        return start == tracking || start == "refs/remotes/\(tracking)"
    }

    /// The commit of the remote-tracking branch pushed to, `nil` when there is none yet.
    private func remoteTip() async throws -> String? {
        let ref = "refs/remotes/\(remote)/\(remoteBranch)"
        return try await project.services.git.refs(in: copy.path).first { $0.fullName == ref }?.target
    }

    /// Counts from the fork point when there is an upstream; a new branch from where its unpushed commits start.
    private func outgoingTotals(root: URL) async throws -> [DiffStat] {
        if hasUpstream, let target {
            return try await details.numstat(from: target, to: "HEAD", in: root)
        }
        return try await details.unpushedNumstat(of: "HEAD", in: root)
    }

    /// Shows the files of an outgoing commit, reading them the first time.
    package func select(_ hash: String) {
        selectedHash = hash
        guard files[hash] == nil else { return }
        Task {
            do {
                let changes = try await project.services.git.changedFiles(.commit(hash), in: copy.path)
                files[hash] = changes.map(GitFileEntry.init(change:))
            } catch {
                gitLog.error("Files of an outgoing commit unreadable: \(String(describing: error), privacy: .private)")
                files[hash] = []
            }
        }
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
        } catch GitError.pushRejected(.staleLease) {
            // Push rejected lists what the remote got meanwhile and offers the update that takes it in.
            self.error = Self.pushMessage(GitError.pushRejected(.staleLease))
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
        let root = copy.path
        // Unless the push went to the upstream, git would pull something else or nothing: name the branch.
        let source = hasUpstream ? nil : UpstreamRef(remote: remote, branch: remoteBranch)
        let uncommitted: UncommittedRestore
        do {
            uncommitted = try await project.services.git.pull(updateMode.pullMode, from: source, in: root)
        } catch {
            self.error = ProjectStore.message(of: error)
            phase = .rejected
            await project.refreshGit()
            return nil
        }
        let how = updateMode == .merge ? "Merged" : "Rebased"
        let done = updateMode == .merge ? "Merged \(target ?? "")" : "Rebased onto \(target ?? "")"
        if case .keptInStash(let stash) = uncommitted {
            // The branch is updated, but the changes are not back: no push, and the notice says where they are.
            phase = .rejected
            await project.refreshGit()
            return GitActionReport.keptInStash(stash, updated: branch, pushSkipped: andPush)
        }
        guard andPush else {
            await project.refreshGit()
            return GitActionReport(
                title: "Updated \(branch): \(GitText.count(incoming.count, "commit"))",
                detail: done,
                showsCommits: true
            )
        }
        do {
            let sent = try await project.services.git.log(
                LogQuery(scope: .revisions(["\(target ?? "")..HEAD"]), limit: Self.outgoingLimit),
                in: root
            )
            // The pull took in what it fetched, so that tip is the one a force push may now replace.
            leaseTip = try await remoteTip()
            try await sendBranch(branch)
            await project.refreshGit()
            return GitActionReport(
                title: "Updated and pushed \(branch)",
                detail: "\(how) · pushed \(GitText.count(sent.count, "commit"))",
                showsCommits: true
            )
        } catch {
            self.error = Self.pushMessage(error)
            switch error {
            case GitError.pushRejected(.needsUpdate), GitError.pushRejected(.staleLease):
                // The remote moved again meanwhile: list what it has now, for the next update.
                await loadIncoming()
            default:
                phase = .rejected
            }
            await project.refreshGit()
            return nil
        }
    }

    private func sendBranch(_ branch: String) async throws {
        // A force push replaces only the remote commit the window showed; a fetch since may have brought more.
        if force, try await remoteTip() != leaseTip { throw GitError.pushRejected(.staleLease) }
        try await project.services.git.push(
            PushRequest(
                remote: remote,
                branch: branch,
                remoteBranch: remoteBranch,
                setUpstream: setsUpstream,
                forceWithLease: force
            ),
            in: copy.path
        )
    }

    private func loadIncoming() async {
        let root = copy.path
        let git = project.services.git
        do {
            // By the main checkout, as every other fetch: a workspace shares its refs, and the fetcher joins a
            // fetch already running for it only under that key.
            try await project.services.fetcher.fetch(project.project.root)
            incoming = try await git.log(
                LogQuery(scope: .revisions(["HEAD..\(target ?? "")"]), limit: Self.outgoingLimit),
                in: root
            )
            leaseTip = try await remoteTip()
        } catch {
            self.error = ProjectStore.message(of: error)
        }
        phase = .rejected
    }

    private static func pushMessage(_ error: any Error) -> String {
        switch error {
        case GitError.pushRejected(.staleLease):
            "The remote branch has commits this branch never took in; nothing was pushed. Update first."
        default:
            ProjectStore.message(of: error)
        }
    }
}
