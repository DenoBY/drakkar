import DrakkarCore
import DrakkarServices
import Foundation

/// What Merge, Push or a pull request of one worktree of a linked workspace does: each acts on that
/// worktree only.
package nonisolated enum LinkedFinish: Sendable {
    case merge
    case pullRequest
    case push
}

/// Work another worktree of a linked workspace keeps that a Merge, Push or pull request of this one
/// leaves out.
package nonisolated struct LinkedLeftover: Sendable, Hashable {
    /// The other worktree, `ws-3 in backend`.
    package var name: String
    /// Uncommitted files, untracked ones included.
    package var uncommitted: Int
    /// Commits not in ``base`` for Merge and a pull request; commits not on origin for Push.
    package var commits: Int
    /// The branch its own Merge goes into, such as `main`.
    package var base: String

    /// Returns the warning a `finish` of this worktree's linked partner shows, `nil` when nothing is left.
    ///
    /// `ws-3 in backend has 1 commit not in main and 2 uncommitted files; they are not merged.`
    package func sentence(for finish: LinkedFinish) -> String? {
        var parts: [String] = []
        if commits > 0 {
            parts.append(
                finish == .push
                    ? ReviewNaming.plural(commits, "unpushed commit", "unpushed commits")
                    : ReviewNaming.plural(commits, "commit", "commits") + " not in \(base)"
            )
        }
        if uncommitted > 0 {
            parts.append(ReviewNaming.plural(uncommitted, "uncommitted file", "uncommitted files"))
        }
        guard !parts.isEmpty else { return nil }
        let one = commits + uncommitted == 1
        let rest =
            switch finish {
            case .merge: one ? "it is not merged." : "they are not merged."
            case .pullRequest: one ? "it is not in this pull request." : "they are not in this pull request."
            case .push: one ? "it was not pushed." : "they were not pushed."
            }
        return "\(name) has \(parts.joined(separator: " and ")); \(rest)"
    }
}

extension ReviewStore {
    /// Reads the other worktrees of the linked workspace `workspace` belongs to, for the warning a
    /// `finish` of `workspace` shows: what they keep that it leaves out.
    ///
    /// A worktree the last check found missing, or that git cannot read, is left out: the warning only
    /// tells, it never stops anything.
    ///
    /// - Returns: One sentence per worktree with work left, joined; `nil` when not linked or none has any.
    func linkedWarning(of workspace: WorkspaceModel, for finish: LinkedFinish) async -> String? {
        guard let project, let app = project.app, let link = app.link(of: workspace) else { return nil }
        var missing = Set<String>()
        if case .unlinked(let gone) = app.state(of: link) { missing = Set(gone.map(PathKey.normalized)) }
        var sentences: [String] = []
        for member in link.others(than: workspace.path) where !missing.contains(PathKey.normalized(member.worktree)) {
            do {
                let leftover = try await leftover(of: member, in: link, for: finish)
                if let sentence = leftover.sentence(for: finish) { sentences.append(sentence) }
            } catch {
                Self.log.error("Reading a linked worktree failed: \(String(describing: error), privacy: .private)")
            }
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// Reads one other worktree of `link`: its uncommitted files and the commits `finish` counts.
    private func leftover(of member: WorkspaceLink.Member, in link: WorkspaceLink, for finish: LinkedFinish)
        async throws -> LinkedLeftover
    {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let other = project.projectStore(at: member.projectRoot)
        let key = PathKey.normalized(member.worktree)
        let model = other?.copies.first { PathKey.normalized($0.path) == key }
        // Its own Merge's target while its project is open; the base it was made from otherwise, and when
        // its main checkout is on a detached HEAD, where `HEAD..HEAD` would count nothing.
        let target = model.flatMap { model in other.map { $0.mergeTarget(of: model) } }
        let hasBranch = target.map { $0.isParent || other?.main.branch != nil } ?? false
        let base = hasBranch ? target?.branch ?? member.base : member.base
        let nested = other.flatMap { store in store.inventory.map { store.nested(in: $0, of: member.worktree) } } ?? []
        let status = try await git.status(in: member.worktree).excluding(nested: nested)
        let commits: Int
        if finish == .push, status.upstream != nil {
            commits = status.ahead
        } else {
            // Without an upstream nothing of the branch is on origin past where it was made.
            commits = try await git.commitCount("\(base)..HEAD", in: member.worktree)
        }
        return LinkedLeftover(
            name: "\(link.name) in \(member.projectRoot.standardizedFileURL.lastPathComponent)",
            uncommitted: status.changes.count,
            commits: commits,
            base: base
        )
    }
}
