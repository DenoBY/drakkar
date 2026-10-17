import DrakkarCore
import DrakkarServices
import Foundation
import Observation

/// A match in Checkout tag or revision.
package struct CheckoutTarget: Sendable, Hashable, Identifiable {
    /// What the match is, which decides how it is checked out.
    package enum Kind: Sendable, Hashable {
        /// A tag: HEAD is left detached at it.
        case tag
        /// A local branch: the main checkout switches to it.
        case local
        /// A remote branch: a local branch tracking it is made, or the existing one is used.
        case remote
        /// A local branch checked out in a workspace: git cannot check it out twice.
        case inWorkspace(String)
        /// A commit: HEAD is left detached at it.
        case commit
    }

    package var id: String { "\(kind)-\(name)" }
    /// Tag, branch or short hash.
    package var name: String
    /// What to pass to git: the full hash for a commit.
    package var revision: String
    package var kind: Kind
    /// The subject of the commit it points to.
    package var subject: String
    /// The date of the commit, for tags and commits.
    package var date: Date?
    /// The commit it points to.
    package var hash: String?

    package init(name: String, revision: String, kind: Kind, subject: String, date: Date? = nil, hash: String? = nil) {
        self.name = name
        self.revision = revision
        self.kind = kind
        self.subject = subject
        self.date = date
        self.hash = hash
    }

    /// False for branches in a workspace.
    package var isAvailable: Bool {
        if case .inWorkspace = kind { return false }
        return true
    }
}

/// A group of matches: TAGS, BRANCHES, RECENT COMMITS.
package struct CheckoutGroup: Sendable, Hashable {
    package var title: String
    package var targets: [CheckoutTarget]
}

/// Checkout tag or revision…: one field over tags, branches and commits.
@Observable
package final class CheckoutStore {
    package let project: ProjectStore
    package var query = "" {
        didSet { refilter() }
    }
    package private(set) var groups: [CheckoutGroup] = []
    package private(set) var selectedID: String?
    package private(set) var isLoading = true
    package private(set) var isCheckingOut = false
    package private(set) var error: String?
    /// Names of the configured remotes, to split remote branch names.
    package private(set) var remotes: [String] = []

    @ObservationIgnored private var targets: [CheckoutTarget] = []
    @ObservationIgnored private var commits: [CheckoutTarget] = []
    @ObservationIgnored private let details: any GitDetails
    @ObservationIgnored private var preselect: String?

    /// Commits searched by message or hash.
    private static let commitLimit = 1000
    /// Commits listed while the field is empty.
    private static let recentCount = 4

    /// Creates the window's model; ``load()`` fills it.
    ///
    /// - Parameters:
    ///   - project: The project whose main checkout changes.
    ///   - details: Reads the remotes.
    ///   - preselect: A tag or branch to highlight first, such as a branch row's.
    package init(project: ProjectStore, details: any GitDetails, preselect: String? = nil) {
        self.project = project
        self.details = details
        self.preselect = preselect
    }

    /// The remote and the branch there of a remote target such as `origin/feature/x`.
    package func remoteBranch(of target: CheckoutTarget) -> UpstreamRef {
        GitText.remoteBranch(target.name, remotes: remotes)
    }

    /// Every match that can be picked, top to bottom.
    package var available: [CheckoutTarget] {
        groups.flatMap(\.targets).filter(\.isAvailable)
    }

    /// The highlighted match.
    package var selected: CheckoutTarget? {
        available.first { $0.id == selectedID }
    }

    /// Number of matches that can be picked, shown while typing.
    package var matchCount: Int { available.count }

    /// Reads tags, branches and recent commits.
    package func load() async {
        let root = project.project.root
        let git = project.services.git
        do {
            let refs = try await git.refs(in: root)
            remotes = try await details.remotes(in: root)
            let log = try await git.log(LogQuery(scope: .all, limit: Self.commitLimit), in: root)
            let subjects = Dictionary(log.map { ($0.hash, $0.subject) }, uniquingKeysWith: { first, _ in first })
            targets = Self.targets(from: refs, subjects: subjects, inWorkspace: project.branchHolders)
            commits = log.map { commit in
                CheckoutTarget(
                    name: GitText.short(commit.hash),
                    revision: commit.hash,
                    kind: .commit,
                    subject: commit.subject,
                    date: commit.date,
                    hash: commit.hash
                )
            }
        } catch {
            self.error = ProjectStore.message(of: error)
        }
        isLoading = false
        refilter()
    }

    /// Tags, then branches other than the current one and its upstream.
    package static func targets(
        from refs: [BranchRef],
        subjects: [String: String],
        inWorkspace: [String: String]
    ) -> [CheckoutTarget] {
        let current = refs.first { $0.isCurrent && $0.kind == .local }
        let hidden = Set([current?.name, current?.upstream].compactMap(\.self))
        var tags: [CheckoutTarget] = []
        var branches: [CheckoutTarget] = []
        for ref in refs where !(ref.kind != .tag && hidden.contains(ref.name)) {
            let subject = subjects[ref.target] ?? ""
            switch ref.kind {
            case .tag:
                tags.append(
                    CheckoutTarget(
                        name: ref.name,
                        // In full: a branch of the same name would win over the short one.
                        revision: ref.fullName,
                        kind: .tag,
                        subject: subject,
                        date: ref.date,
                        hash: ref.target
                    )
                )
            case .local:
                let kind: CheckoutTarget.Kind = inWorkspace[ref.name].map { .inWorkspace($0) } ?? .local
                branches.append(
                    CheckoutTarget(name: ref.name, revision: ref.name, kind: kind, subject: subject, hash: ref.target)
                )
            case .remote:
                branches.append(
                    CheckoutTarget(
                        name: ref.name,
                        revision: ref.name,
                        kind: .remote,
                        subject: subject,
                        hash: ref.target
                    )
                )
            case .head:
                continue
            }
        }
        // Newest tags first, as people look for the latest release.
        tags.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return tags + branches
    }

    private func refilter() {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ target: CheckoutTarget) -> Bool {
            needle.isEmpty || target.name.lowercased().contains(needle) || target.subject.lowercased().contains(needle)
                || (target.kind == .commit && target.revision.hasPrefix(needle))
        }
        let shownCommits =
            needle.isEmpty ? Array(commits.prefix(Self.recentCount)) : commits.filter(matches)
        groups = [
            CheckoutGroup(title: "TAGS", targets: targets.filter { $0.kind == .tag && matches($0) }),
            CheckoutGroup(title: "BRANCHES", targets: targets.filter { $0.kind != .tag && matches($0) }),
            CheckoutGroup(title: needle.isEmpty ? "RECENT COMMITS" : "COMMITS", targets: shownCommits),
        ].filter { !$0.targets.isEmpty }
        if let preselect, !isLoading, let wanted = available.first(where: { $0.name == preselect }) {
            selectedID = wanted.id
            self.preselect = nil
        }
        if selected == nil { selectedID = available.first?.id }
    }

    /// Highlights a match.
    package func select(_ target: CheckoutTarget) {
        guard target.isAvailable else { return }
        selectedID = target.id
    }

    /// Moves the highlight down (`1`) or up (`-1`).
    package func moveSelection(by offset: Int) {
        let list = available
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selectedID } ?? 0
        selectedID = list[max(0, min(list.count - 1, index + offset))].id
    }

    /// Checks out the highlighted match in the main checkout.
    ///
    /// A tag or commit leaves HEAD detached; a remote branch becomes a local one that tracks it,
    /// or switches to the local one of the same name when there is one.
    /// - Returns: The notice to show, `nil` when git refused and ``error`` says why.
    package func checkout() async -> GitActionReport? {
        guard let target = selected, target.isAvailable, !isCheckingOut else { return nil }
        isCheckingOut = true
        error = nil
        let report: GitActionReport
        do {
            report = try await run(target)
        } catch {
            self.error = ProjectStore.message(of: error)
            isCheckingOut = false
            return nil
        }
        isCheckingOut = false
        return report
    }

    /// Checks out `target` in the project's main checkout and reads git's state again.
    private func run(_ target: CheckoutTarget) async throws -> GitActionReport {
        let root = project.project.root
        let git = project.services.git
        let report: GitActionReport
        do {
            switch target.kind {
            case .remote:
                let local = remoteBranch(of: target).branch
                let refs = try await git.refs(in: root)
                if refs.contains(where: { $0.kind == .local && $0.name == local }) {
                    try await git.checkout(local, track: false, in: root)
                    report = GitActionReport(
                        title: "Switched to \(local)",
                        detail: "The local branch of \(target.name)"
                    )
                } else {
                    try await git.checkout(target.name, track: true, in: root)
                    report = GitActionReport(title: "Checked out \(local)", detail: "Tracks \(target.name)")
                }
            case .local:
                try await git.checkout(target.revision, track: false, in: root)
                report = GitActionReport(title: "Switched to \(target.name)", detail: "Your main checkout")
            case .tag, .commit:
                try await git.checkout(target.revision, track: false, in: root)
                report = GitActionReport(
                    title: "Checked out \(target.name)",
                    detail: "Detached HEAD · New branch… keeps commits made here"
                )
            case .inWorkspace(let workspace):
                throw GitError.commandFailed(
                    command: "checkout",
                    status: 1,
                    message: "\(target.name) is checked out in workspace \(workspace)"
                )
            }
        } catch {
            await project.refreshGit()
            throw error
        }
        await project.refreshGit()
        return report
    }
}

extension ProjectStore {
    /// Branch name to the name of the copy that has it checked out.
    ///
    /// Covers workspaces, agents' copies and external worktrees. Git refuses to check a branch out twice, so these are marked, not offered.
    package var branchHolders: [String: String] {
        Dictionary(
            copies.compactMap { copy in copy.branch.map { ($0, copy.name) } },
            uniquingKeysWith: { first, _ in first }
        )
    }
}
