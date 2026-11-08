import DrakkarModel
import DrakkarServices
import Foundation

/// How a parent's branch holds the commits of a copy or a child workspace.
package enum ParentHold: Hashable {
    /// Every commit is in its history.
    case inHistory
    /// `missing` commits are not in its history, but merging them would change no file: they were
    /// squashed or cherry-picked into it. `targetTip` is the commit of the parent's branch that was asked.
    case changes(missing: Int, targetTip: String)
    /// It lacks `missing` commits and what they change.
    case lacks(missing: Int)

    /// True when removing the copy loses nothing the parent's branch does not have.
    package var holdsAll: Bool {
        if case .lacks = self { false } else { true }
    }

    /// Commits not in the history of the parent's branch.
    package var missing: Int {
        switch self {
        case .inHistory: 0
        case .changes(let missing, _), .lacks(let missing): missing
        }
    }
}

/// The two commits a trial merge compared: what it says does not change while neither moves.
struct HeldChangesKey: Hashable {
    let target: String
    let revision: String
}

extension ProjectStore {
    /// The most trial merges ``heldChanges`` keeps; past it, it starts over.
    private static let heldChangesLimit = 256

    /// Reads how `target`, a parent's branch, holds `revision`: all of it in its history, its changes
    /// only, or not.
    ///
    /// The trial merge runs only when the history lacks commits, and its verdict is kept by the commits
    /// of both, so a refresh that finds them unchanged asks git once. Asked by two commits, the whole
    /// answer is kept and git is not asked at all; asked by name, the history is read every time.
    ///
    /// The one rule for whether an agent's copy or child loses anything: Clean up, the removal of
    /// subagents' copies and of merged children all ask it; the trash purge asks git the same
    /// (`GitClient.holds`) before it deletes a branch removed as merged.
    func hold(of revision: String, in target: String) async throws -> ParentHold {
        if Self.isCommit(target), Self.isCommit(revision) {
            return try await hold(ofCommit: revision, inCommit: target)
        }
        let git = services.git
        let root = project.root
        let missing = try await git.commitCount("\(target)..\(revision)", in: root)
        guard missing > 0 else { return .inHistory }
        let refs = try await git.refs(in: root)
        guard let targetTip = Self.commit(of: target, refs: refs), let tip = Self.commit(of: revision, refs: refs)
        else { return .lacks(missing: missing) }
        let held = try await holdsChanges(of: tip, in: targetTip)
        return held ? .changes(missing: missing, targetTip: targetTip) : .lacks(missing: missing)
    }

    /// Reads how the commit `target` holds the commit `revision`; the answer is kept by both, as two
    /// commits always give the same one.
    private func hold(ofCommit revision: String, inCommit target: String) async throws -> ParentHold {
        let key = HeldChangesKey(target: target, revision: revision)
        if let known = parentHolds[key] { return known }
        let missing = try await services.git.commitCount("\(target)..\(revision)", in: project.root)
        let hold: ParentHold
        if missing == 0 {
            hold = .inHistory
        } else {
            let held = try await holdsChanges(of: revision, in: target)
            hold = held ? .changes(missing: missing, targetTip: target) : .lacks(missing: missing)
        }
        if parentHolds.count >= Self.heldChangesLimit { parentHolds.removeAll() }
        parentHolds[key] = hold
        return hold
    }

    /// Whether merging the commit `tip` into the commit `targetTip` would change no file, by git's trial
    /// merge or the verdict kept for these two commits.
    private func holdsChanges(of tip: String, in targetTip: String) async throws -> Bool {
        let key = HeldChangesKey(target: targetTip, revision: tip)
        if let known = heldChanges[key] { return known }
        let held = try await services.git.holdsChanges(targetTip, of: tip, in: project.root)
        if heldChanges.count >= Self.heldChangesLimit { heldChanges.removeAll() }
        heldChanges[key] = held
        return held
    }

    /// The commit `revision` names: a local branch's tip, or the commit itself; `nil` for anything else.
    static func commit(of revision: String, refs: [BranchRef]) -> String? {
        if let ref = refs.first(where: { $0.kind == .local && $0.name == revision }) { return ref.target }
        return isCommit(revision) ? revision : nil
    }

    /// True for a full commit id rather than a name.
    static func isCommit(_ revision: String) -> Bool {
        revision.count >= 40 && revision.allSatisfy(\.isHexDigit)
    }
}
