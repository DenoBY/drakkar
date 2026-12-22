import DrakkarModel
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

@MainActor
package protocol CheckoutProject: GitWindowProject {
    var workspaces: [WorkspaceModel] { get }
    var branchHolders: [String: String] { get }
}

extension ProjectStore: CheckoutProject {}

/// Checkout tag or revision…: one field over tags, branches and commits.
@Observable
package final class CheckoutStore {
    /// The project; weak, so a closed project is freed while its window is still kept.
    package private(set) weak var project: (any CheckoutProject)?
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

    /// Commits searched by message or hash.
    private static let commitLimit = 1000
    /// Commits listed while the field is empty.
    private static let recentCount = 4

    /// Creates the window's model; ``load()`` fills it.
    ///
    /// - Parameters:
    ///   - project: The project whose main checkout changes.
    ///   - details: Reads the remotes.
    package init(project: any CheckoutProject, details: any GitDetails) {
        self.project = project
        self.details = details
    }

    /// The remote and the branch there of a remote target such as `origin/feature/x`.
    package func remoteBranch(of target: CheckoutTarget) -> UpstreamRef {
        GitText.remoteBranch(target.name, remotes: remotes)
    }

    /// Every match that can be picked, top to bottom; kept with ``groups``, as every key reads it.
    package private(set) var available: [CheckoutTarget] = []

    /// The highlighted match.
    package var selected: CheckoutTarget? {
        available.first { $0.id == selectedID }
    }

    /// Number of matches that can be picked, shown while typing.
    package var matchCount: Int { available.count }

    /// Reads tags, branches and recent commits.
    package func load() async {
        guard let project else {
            isLoading = false
            return
        }
        let root = project.project.root
        let git = project.gitClient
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
            self.error = ErrorText.of(error)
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
        available = groups.flatMap(\.targets).filter(\.isAvailable)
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
        guard let project, let target = selected, target.isAvailable, !isCheckingOut else { return nil }
        isCheckingOut = true
        error = nil
        let report: GitActionReport
        do {
            report = try await Self.checkout(target, remotes: remotes, in: project)
        } catch {
            self.error = ErrorText.of(error)
            isCheckingOut = false
            return nil
        }
        isCheckingOut = false
        return report
    }

    /// Checks out a branch of the branch menu at once, as Checkout in its `›` menu does.
    ///
    /// The same path as the window's Checkout: a remote branch becomes a local one that tracks it, or
    /// switches to the local one of the same name.
    /// - Parameters:
    ///   - ref: A local or remote branch.
    ///   - project: The project whose main checkout changes.
    ///   - details: Reads the remotes, to split a remote branch's name.
    /// - Returns: The notice to show.
    /// - Throws: `GitError` when git refuses, such as for a branch checked out in a workspace or changes the
    ///   checkout would overwrite.
    package static func checkout(
        _ ref: BranchRef,
        in project: any CheckoutProject,
        details: any GitDetails
    ) async throws -> GitActionReport {
        let target = target(for: ref, inWorkspace: project.branchHolders)
        let remotes = target.kind == .remote ? try await details.remotes(in: project.project.root) : []
        return try await checkout(target, remotes: remotes, in: project)
    }

    /// The Checkout match of a branch: local, remote, a tag, or held by the copy in `inWorkspace`.
    package static func target(for ref: BranchRef, inWorkspace: [String: String]) -> CheckoutTarget {
        let kind: CheckoutTarget.Kind
        switch ref.kind {
        case .remote: kind = .remote
        case .tag: kind = .tag
        case .local, .head: kind = inWorkspace[ref.name].map { .inWorkspace($0) } ?? .local
        }
        let revision = ref.kind == .tag ? ref.fullName : ref.name
        return CheckoutTarget(name: ref.name, revision: revision, kind: kind, subject: "", hash: ref.target)
    }

    /// Checks out `target` in the project's main checkout and reads git's state again.
    ///
    /// - Parameters:
    ///   - target: The tag, branch or commit to check out.
    ///   - remotes: Names of the configured remotes, to split a remote branch's name.
    ///   - project: The project whose main checkout changes.
    /// - Returns: The notice to show.
    /// - Throws: `GitError` when git refuses.
    private static func checkout(
        _ target: CheckoutTarget,
        remotes: [String],
        in project: any CheckoutProject
    ) async throws -> GitActionReport {
        let root = project.project.root
        let git = project.gitClient
        let report: GitActionReport
        do {
            switch target.kind {
            case .remote:
                let local = GitText.remoteBranch(target.name, remotes: remotes).branch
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
