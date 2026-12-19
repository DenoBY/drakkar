import DrakkarModel
import Foundation
import Observation

/// What the git state of a project needs from the project.
@MainActor
protocol ProjectGitStateDelegate: AnyObject {
    /// The services git is asked through, over the client the project's machine is reached through now.
    var services: StoreServices { get }
    /// Whether the project is a repository; refs are read only from one.
    var repository: RepositoryState { get }
    /// Changes what is kept about the project, starting from the saved entry.
    func updatePreferences(_ change: (inout ProjectPreferences) -> Void)
}

/// The git state of a project's main checkout as last read: its branch against its upstream, its changes, a merge or
/// rebase stopped halfway, the refs and the branches the user starred.
@MainActor
@Observable
package final class ProjectGitState {
    static let log = DrakkarLog(.workspaces)

    /// Commits the main branch is ahead of and behind its upstream.
    package internal(set) var ahead = 0
    package internal(set) var behind = 0
    /// Goes up each time refs may have moved: a ref file changed, or the full pass ran.
    ///
    /// The Git log reads its labels again on it, as a push of a branch not checked out changes none of the counts.
    package internal(set) var refsRevision = 0
    /// The branches ``branchRefs()`` read last and the ``refsRevision`` that read began at.
    @ObservationIgnored var lastRefsRead: (revision: Int, refs: [BranchRef])?
    /// The main branch's upstream, which ``ahead`` and ``behind`` compare with; `nil` until the
    /// status is first read, so the tooltip does not call a tracking branch unpushed meanwhile.
    package internal(set) var upstream: UpstreamState?
    /// Branches the user starred, and default ones they unstarred; ``isFavourite(_:)`` reads them.
    package internal(set) var branchFavourites: BranchFavourites
    /// The branch `origin/HEAD` names, else `main` or `master`, read with the refs; `nil` before that or
    /// when there is none.
    package internal(set) var defaultBranch: String?
    /// Files with uncommitted changes in the main checkout.
    package internal(set) var uncommittedCount = 0
    /// The part of ``uncommittedCount`` that touches tracked files; untracked files alone leave it zero.
    package internal(set) var trackedChangeCount = 0
    /// The merge or rebase stopped halfway in the main checkout.
    package internal(set) var inProgress: GitOperation?
    /// The local branches as last read for where workspaces merge, `nil` before any read
    /// (``readLocalBranches()``): a base checked out nowhere is merged into only once found here.
    package internal(set) var localBranches: Set<String>?
    /// The project whose git state this is.
    @ObservationIgnored weak var delegate: (any ProjectGitStateDelegate)?
    /// The project's main checkout.
    let root: URL

    init(root: URL, branchFavourites: BranchFavourites) {
        self.root = root
        self.branchFavourites = branchFavourites
    }

    /// True when the main checkout has uncommitted changes.
    package var hasUncommittedChanges: Bool { uncommittedCount > 0 }

    /// Whether Push… of the project's own branch has nothing to send: it tracks an upstream it is not ahead of.
    package var isUpToDateWithUpstream: Bool {
        guard case .tracking = upstream else { return false }
        return ahead == 0
    }

    /// Takes the upstream counts and changes of the main checkout's `status`, as just read.
    func take(_ status: StatusSnapshot) {
        ahead = status.ahead
        behind = status.behind
        let upstream = status.upstreamState
        if upstream != self.upstream { self.upstream = upstream }
        uncommittedCount = status.changes.count
        trackedChangeCount = status.changes.filter { $0.kind != .untracked }.count
    }

    /// Local and remote branches and tags, for the branch menu and the New workspace form.
    package func branchRefs() async -> [BranchRef] {
        let revision = refsRevision
        let refs = await readBranchRefs()
        // A read that began before another one's finished last: the other's refs are as new or newer.
        if revision >= lastRefsRead?.revision ?? .min { lastRefsRead = (revision, refs) }
        return refs
    }

    /// The branches ``branchRefs()`` read last; none before its first read.
    package var lastBranchRefs: [BranchRef] {
        lastRefsRead?.refs ?? []
    }

    /// Whether the refs moved since ``branchRefs()`` began its last read, or it never read them.
    package var branchRefsAreStale: Bool {
        lastRefsRead?.revision != refsRevision
    }

    private func readBranchRefs() async -> [BranchRef] {
        guard let delegate, delegate.repository.isGit else { return [] }
        async let defaultBranchRead: Void = refreshDefaultBranch()
        do {
            let refs = try await delegate.services.git.refs(in: root)
            pruneFavourites(keeping: refs)
            await defaultBranchRead
            return refs
        } catch {
            Self.log.error("Reading refs failed", error: error)
            return []
        }
    }

    /// Reads the local branches again, for where workspaces merge.
    func readLocalBranches() async {
        guard let services = delegate?.services else { return }
        let refs: [BranchRef]
        do {
            refs = try await services.git.refs(in: root)
        } catch {
            gitLog.error("Local branches unread", error: error)
            return
        }
        let names = Set(refs.filter { $0.kind == .local }.map(\.name))
        if localBranches != names { localBranches = names }
    }
}
