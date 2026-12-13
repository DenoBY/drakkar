import DrakkarModel
import DrakkarServices
import Foundation

/// A branch of the Git log's tree, local or remote.
package struct BranchKey: Sendable, Hashable {
    /// The project of a folder of several repositories; `nil` for the single repository.
    package var project: String?
    /// The full ref name: `refs/heads/x`, `refs/remotes/origin/x`.
    package var ref: String

    package init(project: String?, ref: String) {
        self.project = project
        self.ref = ref
    }
}

/// Why Delete leaves a branch picked with others in place.
package enum BranchKeptReason: Sendable, Hashable {
    /// The branch checked out in the project's main checkout.
    case current
    /// A local branch checked out in a workspace, an agent's copy or another worktree, named here.
    case checkedOut(in: String)
    /// A remote branch of a remote the repository does not have configured.
    case unknownRemote
    /// A local branch that was merged when Delete was chosen and is not any more, so it would go without asking.
    case noLongerMerged
    /// A branch that points at another commit than when Delete was chosen: it may hold commits nobody was told
    /// about.
    case moved

    /// The reason for people: `current branch`.
    package var text: String {
        switch self {
        case .current: "current branch"
        case .checkedOut: "checked out in a worktree"
        case .unknownRemote: "unknown remote"
        case .noLongerMerged: "no longer merged"
        case .moved: "moved since"
        }
    }
}

/// What Delete does with the branches picked in the Git log's tree: merged local ones go at once, unmerged
/// local and remote ones after a question, the current one and those checked out elsewhere stay.
package struct BranchDeletionPlan: Sendable, Hashable {
    /// Where a merged local branch's commits are kept.
    package enum Merge: Sendable, Hashable {
        /// In HEAD.
        case intoHead
        /// Only in its own upstream, by short name, such as `origin/x`.
        case intoUpstream(String)
    }

    /// A branch that goes.
    package struct Item: Sendable, Hashable {
        package var key: BranchKey
        package var ref: BranchRef
        /// Where a merged local branch's commits are kept; `nil` for an unmerged or a remote one.
        package var merge: Merge?
        /// The remote and the branch there of a remote branch; `nil` for a local one.
        package var remote: UpstreamRef?
    }

    /// A branch that stays, and why.
    package struct Kept: Sendable, Hashable {
        package var key: BranchKey
        package var ref: BranchRef
        package var reason: BranchKeptReason
    }

    /// Local branches whose commits are kept elsewhere: they go without a question.
    package internal(set) var merged: [Item] = []
    /// Local branches with commits that may be on no other branch.
    package internal(set) var unmerged: [Item] = []
    /// Remote branches: they are deleted on the remote for everyone.
    package internal(set) var remote: [Item] = []
    package internal(set) var kept: [Kept] = []
    /// The branch checked out in the main checkout of the first project with picked branches, for
    /// `merged into main`; `nil` when HEAD is detached.
    package internal(set) var head: String?

    /// Every branch that goes: merged, unmerged, then remote ones.
    package var going: [Item] {
        merged + unmerged + remote
    }

    /// Moves `item` from the branches that go to those that stay, for `reason`.
    mutating func keep(_ item: Item, because reason: BranchKeptReason) {
        merged.removeAll { $0.key == item.key }
        unmerged.removeAll { $0.key == item.key }
        remote.removeAll { $0.key == item.key }
        kept.append(Kept(key: item.key, ref: item.ref, reason: reason))
    }

    /// How many branches go: the N of `Delete N branches`.
    package var count: Int {
        merged.count + unmerged.count + remote.count
    }

    /// True when Delete asks first, as work or a remote branch is lost: the menu item ends with `…`.
    package var asks: Bool {
        !unmerged.isEmpty || !remote.isEmpty
    }

    /// The note of the menu item: why it is off when nothing goes (`current branch`, `2 kept`), otherwise how
    /// many branches stay (`1 kept`); `nil` when every branch goes.
    package var note: String? {
        guard !kept.isEmpty else { return nil }
        if going.isEmpty, kept.count == 1 { return kept[0].reason.text }
        return "\(kept.count) kept"
    }

    /// Classifies the picked branches; branches gone from the refs and tags are left out.
    ///
    /// - Parameters:
    ///   - keys: The picked branches.
    ///   - sources: What each project knows about its branches, by project name; `nil` for the single repository.
    ///   - order: The projects in the order the tree shows them.
    /// - Returns: The plan, each group in the projects' order and then the refs' order.
    static func make(_ keys: Set<BranchKey>, sources: [String?: BranchSource], order: [String?]) -> Self {
        var plan = Self()
        for name in order {
            guard let source = sources[name] else { continue }
            let picked = Set(keys.filter { $0.project == name }.map(\.ref))
            let refs = source.refs.filter { picked.contains($0.fullName) && $0.kind != .tag }
            guard !refs.isEmpty else { continue }
            if plan.head == nil {
                plan.head = source.refs.first { $0.kind == .local && $0.isCurrent }?.name
            }
            plan.add(refs, of: name, source: source)
        }
        return plan
    }

    /// Adds the picked branches of one project.
    private mutating func add(_ refs: [BranchRef], of name: String?, source: BranchSource) {
        var locals: [BranchRef] = []
        var remotes: [Item] = []
        for ref in refs {
            let key = BranchKey(project: name, ref: ref.fullName)
            if ref.kind == .remote {
                if let split = GitParser.remoteBranch(ref.name, remotes: source.remotes) {
                    remotes.append(Item(key: key, ref: ref, remote: split))
                } else {
                    kept.append(Kept(key: key, ref: ref, reason: .unknownRemote))
                }
            } else if ref.isCurrent {
                kept.append(Kept(key: key, ref: ref, reason: .current))
            } else if let holder = source.holders[ref.name] {
                kept.append(Kept(key: key, ref: ref, reason: .checkedOut(in: holder)))
            } else {
                locals.append(ref)
            }
        }
        // A branch merged only into its upstream loses its commits when that upstream goes with it.
        let deleting = Set(locals.map(\.fullName) + remotes.map(\.ref.fullName))
        for ref in locals {
            let key = BranchKey(project: name, ref: ref.fullName)
            guard source.merged.isMerged(ref.name, deleting: deleting) else {
                unmerged.append(Item(key: key, ref: ref))
                continue
            }
            let upstream = source.merged.intoUpstream[ref.name].map(Self.shortName)
            let merge = source.merged.intoHead.contains(ref.name) ? Merge.intoHead : .intoUpstream(upstream ?? "")
            merged.append(Item(key: key, ref: ref, merge: merge))
        }
        remote += remotes
    }

    /// `origin/x` for `refs/remotes/origin/x`.
    private static func shortName(_ ref: String) -> String {
        let prefix = "refs/remotes/"
        return ref.hasPrefix(prefix) ? String(ref.dropFirst(prefix.count)) : ref
    }

    /// Every branch the plan was made of, going or kept.
    var keys: Set<BranchKey> {
        Set(going.map(\.key) + kept.map(\.key))
    }

    /// The plan to carry out, which the user agreed to, now that `fresh` was read again just before deleting:
    /// only what this plan let go goes, at the commit it showed; a branch that moved since, or that it let go
    /// without a question and now needs one, is kept.
    func confirmed(by fresh: Self) -> Self {
        let seen = Dictionary(going.map { ($0.key, $0.ref.target) }) { first, _ in first }
        let asked = Set((unmerged + remote).map(\.key))
        let unmoved = { (item: Item) in seen[item.key] == item.ref.target }
        let moved = fresh.going.filter { seen[$0.key] != nil && !unmoved($0) }
        var plan = fresh
        plan.merged = fresh.merged.filter(unmoved)
        plan.unmerged = fresh.unmerged.filter { asked.contains($0.key) && unmoved($0) }
        plan.remote = fresh.remote.filter { asked.contains($0.key) && unmoved($0) }
        let noLongerMerged = fresh.unmerged.filter { !asked.contains($0.key) && unmoved($0) }
        let stays: [Kept] = fresh.kept.filter { seen[$0.key] != nil }
        let late: [Kept] =
            moved.map { Kept(key: $0.key, ref: $0.ref, reason: .moved) }
            + noLongerMerged.map { Kept(key: $0.key, ref: $0.ref, reason: .noLongerMerged) }
        plan.kept = kept + stays + late
        return plan
    }
}

/// What a project of the Git log knows about its branches, for ``BranchDeletionPlan``.
struct BranchSource: Sendable {
    var refs: [BranchRef]
    var remotes: [String]
    var merged: MergedBranches
    /// Local branch name to the copy that has it checked out.
    var holders: [String: String]
}

/// The local branches a deletion removed, as Undo puts them back.
package struct BranchDeletionUndo: Sendable, Hashable {
    /// A deleted local branch.
    package struct Branch: Sendable, Hashable {
        package var key: BranchKey
        /// The short name: `feature/x`.
        package var name: String
        /// The commit it pointed to.
        package var target: String
        /// Its upstream as its config had it.
        package var tracking: BranchTracking?
        package var isFavourite: Bool
    }

    package var branches: [Branch]
}

/// What a deletion did, for its notice.
package struct BranchDeletionResult: Sendable, Hashable {
    /// A branch git refused to delete.
    package struct Failure: Sendable, Hashable {
        package var item: BranchDeletionPlan.Item
        /// The reason for people.
        package var message: String
    }

    /// The plan carried out, read again just before.
    package var plan: BranchDeletionPlan
    /// The branches deleted, in the plan's order.
    package var deleted: [BranchDeletionPlan.Item]
    package var failures: [Failure]
    /// Puts the deleted local branches back; `nil` when none was deleted.
    package var undo: BranchDeletionUndo?

    /// The branches that stayed and why: `Kept: main — current branch`; `nil` when none did.
    package var keptLine: String? {
        guard !plan.kept.isEmpty else { return nil }
        return "Kept: " + plan.kept.map { "\($0.ref.name) — \($0.reason.text)" }.joined(separator: ", ")
    }

    /// What git refused, a line per branch: `origin/x: protected branch`.
    package var failureLines: [String] {
        failures.map { "\($0.item.ref.name): \($0.message)" }
    }
}

/// What an Undo of a deletion did.
package struct BranchRestoreResult: Sendable, Hashable {
    /// The branches put back.
    package var restored: [BranchDeletionUndo.Branch]
    /// What git refused, a line per branch: `x: a branch named 'x' already exists`.
    package var failureLines: [String]
}
