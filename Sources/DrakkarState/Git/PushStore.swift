import DrakkarModel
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
        keptInStash(stash, done: "Updated \(branch)", by: "the update", pushSkipped: pushSkipped)
    }

    /// The notice of a git action, `done` such as `Merged login into main`, that went through while the
    /// uncommitted changes clashed with it, `action` such as `the merge`, and stay in `stash`.
    static func keptInStash(_ stash: String, done: String, by action: String, pushSkipped: Bool = false)
        -> GitActionReport
    {
        GitActionReport(
            title: "\(done) · your changes stay in stash \(GitText.short(stash))",
            detail: "They conflict with \(action): the clashing files have conflict markers."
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

extension PushRequest {
    /// Sends `branch` to `destination`, recording it as the upstream when the destination says so.
    init(_ branch: String, to destination: PushStore.Destination) {
        self.init(
            remote: destination.remote,
            branch: branch,
            remoteBranch: destination.branch,
            setUpstream: destination.setsUpstream
        )
    }
}

@MainActor
package protocol PushProject: GitWindowProject, GitActivityProject {
    var main: WorkspaceModel { get }
    var gitFetcher: RepositoryFetcher { get }
}

extension ProjectStore: PushProject {}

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

    /// What the files on the right are of.
    package enum Selection: Sendable, Hashable {
        /// Everything that leaves.
        case allChanges
        /// Outgoing commits by hash, never none.
        case commits(Set<String>)

        /// True when `hash` is one of the selected commits.
        package func contains(_ hash: String) -> Bool {
            if case .commits(let hashes) = self { hashes.contains(hash) } else { false }
        }
    }

    /// The project; weak, so a closed project is freed while its window or its push is still kept.
    package private(set) weak var project: (any PushProject)?
    /// The copy whose branch is pushed: the main checkout or a workspace.
    package let copy: WorkspaceModel
    package private(set) var phase = Phase.loading
    /// The local branch, `nil` when HEAD is detached.
    package private(set) var branch: String?
    /// The remote branch: the upstream, or the same name on `origin` (else the first remote).
    package private(set) var target: String?
    /// Commits the remote does not have yet, newest first.
    package private(set) var outgoing: [Commit] = []
    /// Files of the outgoing commits read so far, by hash: of the commits selected, and of those all changes adds
    /// up when a new branch's commits start from several pushed commits.
    package private(set) var files: [String: [GitFileEntry]] = [:]
    /// Everything that leaves, one entry per file.
    package private(set) var totals: [GitFileEntry] = []
    /// What the files on the right are of; all changes when the window opens.
    package private(set) var selection = Selection.allChanges
    /// The commit clicked or stepped to last: a range and the arrow keys go from it.
    package private(set) var anchor: String?
    /// `user.name` from git's config: the author of commits by anyone else is shown. `nil` when it is not set.
    package private(set) var userName: String?
    /// Commits the remote got meanwhile, after a rejected push.
    package private(set) var incoming: [Commit] = []
    package var updateMode: UpdateMode
    /// Overwrites the remote branch, after an amend of a pushed commit.
    package let force: Bool
    /// Changed tracked files in the copy, stashed around an update after a rejected push; untracked ones stay.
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
    /// The project's main checkout, which every fetch goes by.
    @ObservationIgnored private let mainRoot: URL
    @ObservationIgnored private let git: any GitClient
    @ObservationIgnored private let fetcher: RepositoryFetcher
    /// Commits whose files are being read or were read.
    @ObservationIgnored private var requestedFiles: Set<String> = []
    /// Diffs over the spans of files that several selected commits touch, by span: those files' line counts.
    private var spanFiles: [CommitSpan: [FileChange]] = [:]
    /// The paths each span's diff is read over.
    private var spanPathsRead: [CommitSpan: Set<String>] = [:]
    /// The read of span diffs under way, and the paths of each span it reads.
    @ObservationIgnored private var spanRead: (task: Task<Void, Never>, wanted: [CommitSpan: [String]])?

    private static let outgoingLimit = 500
    /// The most spans read for one selection, a git process each: a ⌘-selection of a few scattered commits stays
    /// exact, and a wide one does not start dozens of processes; files of further spans keep their counts added up.
    private static let spanReadLimit = 8

    /// Creates the window's model; ``load()`` fills it.
    ///
    /// - Parameters:
    ///   - project: The project pushed from.
    ///   - copy: The copy whose branch is pushed; the main checkout when `nil`.
    ///   - details: Upstream, remote and range reads.
    ///   - force: Pushes with `--force-with-lease`, after an amend of a pushed commit.
    ///   - updateMode: How a rejected push brings the remote's commits in.
    package init(
        project: any PushProject,
        copy: WorkspaceModel? = nil,
        details: any GitDetails,
        force: Bool = false,
        updateMode: UpdateMode = .merge
    ) {
        self.project = project
        self.copy = copy ?? project.main
        mainRoot = project.project.root
        git = project.gitClient
        fetcher = project.gitFetcher
        self.details = details
        self.force = force
        self.updateMode = updateMode
    }

    /// The selected commits, newest first; none for all changes.
    package var selectedCommits: [Commit] {
        outgoing.filter { selection.contains($0.hash) }
    }

    /// The files of the selection: everything that leaves, one commit's files, or the files of several as one
    /// change, zipped as ``ChangeZip/files(of:)`` does, of the commits read so far.
    ///
    /// A file several of them touch has the line counts of its diff across them; while that is being read, their
    /// counts added up, so the list stays as it is and only the numbers change.
    package var selectedFiles: [GitFileEntry] {
        guard case .commits = selection else { return totals }
        let commits = selectedCommits
        if commits.count == 1 { return files[commits[0].hash] ?? [] }
        return selectedZip.map { file in
            let counts = file.span.flatMap { span in
                spanPathsRead[span]?.isSuperset(of: file.paths) == true ? spanFiles[span] ?? [] : nil
            }
            return GitFileEntry(change: file.change(counts: counts))
        }
    }

    /// The files of the selected commits read so far, zipped oldest first.
    private var selectedZip: [ZippedChange] {
        ChangeZip.files(
            of: selectedCommits.reversed().compactMap { commit in
                files[commit.hash].map { entries in
                    CommitChanges(
                        hash: commit.hash,
                        parent: commit.parents.first,
                        changes: entries.map {
                            FileChange(
                                path: $0.path,
                                oldPath: $0.oldPath,
                                kind: $0.kind,
                                additions: $0.additions,
                                deletions: $0.deletions
                            )
                        }
                    )
                }
            }
        )
    }

    /// True when the author of `commit` is shown: someone else made it, or git has no `user.name`.
    package func showsAuthor(of commit: Commit) -> Bool {
        commit.author != userName
    }

    /// True when Push can run.
    package var canPush: Bool {
        phase == .ready && branch != nil && target != nil && (!outgoing.isEmpty || force)
    }

    /// Reads the branch, its target on the remote and the commits that would go there.
    package func load() async {
        let root = copy.path
        do {
            let status = try await git.status(in: root)
            guard let branch = status.branch else {
                error = "HEAD is detached: check out a branch to push."
                phase = .ready
                return
            }
            self.branch = branch
            uncommittedCount = status.stashablePaths.count
            // Without a name every author is shown; failing to read it does not stop Push.
            userName = (try? await details.userName(in: root)) ?? nil
            let destination: Destination
            let upstream: UpstreamRef?
            switch try await Self.route(of: branch, status: status, in: root, git: git, details: details) {
            case .to(let found, let tracked): (destination, upstream) = (found, tracked)
            case .refused(let reason):
                error = reason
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
            totals = try await outgoingFiles(root: root)
            leaseTip = try await remoteTip()
            if outgoing.isEmpty, !force { error = "Nothing to push: \(target ?? "the remote") has every commit." }
        } catch {
            self.error = ErrorText.of(error)
        }
        phase = .ready
        selectAllChanges()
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

    /// Where git's config sends a branch, or why it goes nowhere.
    enum Route: Hashable {
        /// To `destination`; `upstream` is the branch's, `nil` when it has none or the remote branch is gone.
        case to(Destination, upstream: UpstreamRef?)
        /// Nowhere, for the reason given: `push.default` is `nothing`, or there is no remote.
        case refused(String)
    }

    /// Reads git's config and picks where `branch` goes, as ``destination(of:upstream:isAccidental:config:remotes:)``
    /// does: Push… and Review's Push go by it alike.
    ///
    /// - Parameters:
    ///   - branch: The local branch.
    ///   - status: The status of the copy the branch is checked out in.
    ///   - root: The copy.
    ///   - git: Reads the remote's default branch.
    ///   - details: Reads the upstream, the remotes and the push config.
    /// - Returns: The destination with the branch's upstream, or why the branch goes nowhere.
    /// - Throws: git's error reading the config or the refs.
    static func route(
        of branch: String,
        status: StatusSnapshot,
        in root: URL,
        git: any GitClient,
        details: any GitDetails
    ) async throws -> Route {
        // A gone upstream has nothing to compare with: the branch goes out as one without.
        let upstream = status.existingUpstream == nil ? nil : try await details.upstream(of: branch, in: root)
        let remotes = try await details.remotes(in: root)
        let config = PushConfig(
            remote: try await details.pushRemote(of: branch, in: root).flatMap { remotes.contains($0) ? $0 : nil },
            mode: PushMode(config: try await details.pushDefault(in: root))
        )
        guard config.mode != .nothing else {
            return .refused(
                "push.default is nothing: git pushes only what the command names. "
                    + "Push in a terminal with git push <remote> \(branch)."
            )
        }
        let accidental = try await Self.isAccidental(upstream, of: branch, root: root, git: git, details: details)
        guard
            let destination = Self.destination(
                of: branch,
                upstream: upstream,
                isAccidental: accidental,
                config: config,
                remotes: remotes
            )
        else { return .refused("There is no remote to push to. Add one with git remote add.") }
        return .to(destination, upstream: upstream)
    }

    /// True when `upstream` is one the branch got without anyone choosing it: the local repository (`.`),
    /// the remote's default branch, or the remote branch it was created from, as `branch.autoSetupMerge`
    /// records for `switch --create feature origin/main`.
    private static func isAccidental(
        _ upstream: UpstreamRef?,
        of branch: String,
        root: URL,
        git: any GitClient,
        details: any GitDetails
    ) async throws -> Bool {
        guard let upstream else { return false }
        if upstream.remote == "." { return true }
        if upstream.branch == branch { return false }
        if try await git.defaultBranch(remote: upstream.remote, in: root) == upstream.branch { return true }
        let tracking = "\(upstream.remote)/\(upstream.branch)"
        let start = try await details.createdFrom(branch, in: root)
        return start == tracking || start == "refs/remotes/\(tracking)"
    }

    /// The commit of the remote-tracking branch pushed to, `nil` when there is none yet.
    private func remoteTip() async throws -> String? {
        let ref = "refs/remotes/\(remote)/\(remoteBranch)"
        return try await git.refs(in: copy.path).first { $0.fullName == ref }?.target
    }

    /// The files from the fork point when there is an upstream; a new branch's from where its unpushed commits
    /// start, or each of them but merges zipped as ``ChangeZip/files(of:)`` does when they start from several
    /// commits none of which holds the others, with their counts added up: a diff across them would count what the
    /// merges of pushed commits among them brought in too.
    private func outgoingFiles(root: URL) async throws -> [GitFileEntry] {
        if hasUpstream, let target {
            let changes = try await git.changedFiles(.committedSinceMergeBase(base: target), in: root)
            return changes.map(GitFileEntry.init(change:))
        }
        if let changes = try await details.unpushedChangedFiles(of: "HEAD", in: root) {
            return changes.map(GitFileEntry.init(change:))
        }
        // Every unpushed commit, not only the ones listed; merges are left out: they bring what is pushed already.
        let commits = try await details.unpushedCommits(of: "HEAD", in: root)
        let read = try await details.changedFiles(ofCommits: commits, in: root)
        let listed = Set(outgoing.map(\.hash))
        for hash in commits where listed.contains(hash) {
            files[hash] = read[hash]?.changes.map(GitFileEntry.init(change:)) ?? []
            requestedFiles.insert(hash)
        }
        return ChangeZip.files(of: commits.compactMap { read[$0] }).map { GitFileEntry(change: $0.change(counts: nil)) }
    }

    // MARK: - Selection

    /// Shows everything that leaves.
    package func selectAllChanges() {
        stopReadingSpans()
        selection = .allChanges
        anchor = nil
    }

    /// Shows the files of one outgoing commit.
    package func select(_ hash: String) {
        stopReadingSpans()
        selection = .commits([hash])
        anchor = hash
        readSelectedFiles()
    }

    /// Adds `hash` to the selected commits or takes it out, as a ⌘-click does; taking out the last one shows
    /// all changes, and with all changes shown it starts a new selection.
    package func toggle(_ hash: String) {
        stopReadingSpans()
        guard case .commits(var hashes) = selection else { return select(hash) }
        if hashes.remove(hash) == nil { hashes.insert(hash) }
        guard !hashes.isEmpty else { return selectAllChanges() }
        selection = .commits(hashes)
        anchor = hash
        readSelectedFiles()
    }

    /// Selects the outgoing commits from the anchor to `hash`, as a ⇧-click does; the anchor stays, so the next
    /// ⇧-click spans from it again.
    package func extendSelection(to hash: String) {
        stopReadingSpans()
        guard let anchor, let from = outgoing.firstIndex(where: { $0.hash == anchor }),
            let to = outgoing.firstIndex(where: { $0.hash == hash })
        else { return select(hash) }
        selection = .commits(Set(outgoing[min(from, to)...max(from, to)].map(\.hash)))
        readSelectedFiles()
    }

    /// Moves to the next commit down (`1`) or up (`-1`) from the anchor, selecting that one alone: up from the
    /// first commit shows all changes, down from all changes the first commit.
    package func step(by offset: Int) {
        let current = anchor.flatMap { anchor in outgoing.firstIndex { $0.hash == anchor } }
        guard let current else {
            if offset > 0, let first = outgoing.first { select(first.hash) }
            return
        }
        let next = current + offset
        if next < 0 { return selectAllChanges() }
        select(outgoing[min(next, outgoing.count - 1)].hash)
    }

    /// Reads the files of the selected commits not read yet, all with one git process, then the diffs of the files
    /// several of them touch.
    private func readSelectedFiles() {
        guard case .commits(let hashes) = selection else { return }
        let missing = outgoing.map(\.hash).filter { hashes.contains($0) && !requestedFiles.contains($0) }
        guard !missing.isEmpty else { return readSelectedSpans() }
        requestedFiles.formUnion(missing)
        Task {
            do {
                let read = try await details.changedFiles(ofCommits: missing, in: copy.path)
                for hash in missing { files[hash] = read[hash]?.changes.map(GitFileEntry.init(change:)) ?? [] }
            } catch {
                gitLog.error("Files of outgoing commits unreadable", error: error)
                for hash in missing { files[hash] = [] }
            }
            // The selection may have changed meanwhile: the diffs are of the one there is now.
            readSelectedSpans()
        }
    }

    /// Reads the diffs over the spans of files several selected commits touch, once every selected commit's files
    /// are in: a git process per span, at most ``spanReadLimit``, over the paths not read yet.
    private func readSelectedSpans() {
        guard case .commits(let hashes) = selection, hashes.count > 1,
            selectedCommits.allSatisfy({ files[$0.hash] != nil })
        else { return }
        let zipped = selectedZip
        var spans: [CommitSpan] = []
        for case let span? in zipped.map(\.span) where spans.count < Self.spanReadLimit && !spans.contains(span) {
            spans.append(span)
        }
        // A file's paths are read together, so that git sees a rename whole.
        let wanted = ChangeZip.spans(
            of: zipped.filter { file in
                file.span.map { spans.contains($0) && spanPathsRead[$0]?.isSuperset(of: file.paths) != true } ?? false
            }
        )
        if spanRead?.wanted == wanted { return }
        stopReadingSpans()
        guard !wanted.isEmpty else { return }
        let task = Task {
            do {
                let read = try await details.changedFiles(over: wanted, in: copy.path)
                // Another selection took over meanwhile: these counts are not of it.
                guard !Task.isCancelled else { return }
                for (span, paths) in wanted {
                    // Newest first: a file read again is found in the read that named all its paths.
                    spanFiles[span] = (read[span] ?? []) + (spanFiles[span] ?? [])
                    spanPathsRead[span, default: []].formUnion(paths)
                }
            } catch {
                guard !Task.isCancelled else { return }
                // The files keep their commits' counts added up.
                gitLog.error("Diffs of selected commits unreadable", error: error)
            }
            spanRead = nil
        }
        spanRead = (task, wanted)
    }

    /// Stops reading the diffs of the selected commits, as when the window closes; its git process ends.
    package func stopReadingSpans() {
        spanRead?.task.cancel()
        spanRead = nil
    }

    /// Pushes; a rejection lists the incoming commits instead of finishing.
    ///
    /// - Returns: The notice to show when the push went through, `nil` otherwise.
    package func push() async -> GitActionReport? {
        guard canPush, let branch else { return nil }
        stopReadingSpans()
        phase = .pushing
        error = nil
        do {
            try await sendBranch(branch)
        } catch GitError.pushRejected(.needsUpdate) {
            await loadIncoming()
            return nil
        } catch GitError.pushRejected(.staleLease) {
            // Push rejected lists what the remote got meanwhile and offers the update that takes it in.
            self.error = GitError.pushRejected(.staleLease).sentence
            await loadIncoming()
            return nil
        } catch {
            self.error = ErrorText.of(error)
            phase = .ready
            return nil
        }
        await project?.refreshGit()
        return GitActionReport(
            title: "Pushed \(branch) to \(target ?? remote)",
            detail: force
                ? "Forced · \(plural(outgoing.count, "commit"))" : plural(outgoing.count, "commit")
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
            uncommitted = try await git.pull(updateMode.pullMode, from: source, in: root)
        } catch {
            self.error = ErrorText.of(error)
            phase = .rejected
            await project?.refreshGit()
            return nil
        }
        let how = updateMode == .merge ? "Merged" : "Rebased"
        let done = updateMode == .merge ? "Merged \(target ?? "")" : "Rebased onto \(target ?? "")"
        if case .keptInStash(let stash) = uncommitted {
            // The branch is updated, but the changes are not back: no push, and the notice says where they are.
            phase = .rejected
            await project?.refreshGit()
            return GitActionReport.keptInStash(stash, updated: branch, pushSkipped: andPush)
        }
        guard andPush else {
            await project?.refreshGit()
            return GitActionReport(
                title: "Updated \(branch): \(plural(incoming.count, "commit"))",
                detail: done,
                showsCommits: true
            )
        }
        do {
            let sent = try await git.log(
                LogQuery(scope: .revisions(["\(target ?? "")..HEAD"]), limit: Self.outgoingLimit),
                in: root
            )
            // The pull took in what it fetched, so that tip is the one a force push may now replace.
            leaseTip = try await remoteTip()
            try await sendBranch(branch)
            await project?.refreshGit()
            return GitActionReport(
                title: "Updated and pushed \(branch)",
                detail: "\(how) · pushed \(plural(sent.count, "commit"))",
                showsCommits: true
            )
        } catch {
            self.error = ErrorText.of(error)
            switch error {
            case GitError.pushRejected(.needsUpdate), GitError.pushRejected(.staleLease):
                // The remote moved again meanwhile: list what it has now, for the next update.
                await loadIncoming()
            default:
                phase = .rejected
            }
            await project?.refreshGit()
            return nil
        }
    }

    private func sendBranch(_ branch: String) async throws {
        // A force push replaces only the remote commit the window showed; a fetch since may have brought more.
        if force, try await remoteTip() != leaseTip { throw GitError.pushRejected(.staleLease) }
        try await git.push(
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
        do {
            // By the main checkout, as every other fetch: a workspace shares its refs, and the fetcher joins a
            // fetch already running for it only under that key.
            try await fetcher.fetch(mainRoot)
            incoming = try await git.log(
                LogQuery(scope: .revisions(["HEAD..\(target ?? "")"]), limit: Self.outgoingLimit),
                in: root
            )
            leaseTip = try await remoteTip()
        } catch {
            self.error = ErrorText.of(error)
        }
        phase = .rejected
    }
}
