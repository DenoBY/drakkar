import DrakkarModel
import Foundation

/// The refs that one read of copies' work shares: one `git for-each-ref` for all of them.
struct CopyRefs {
    /// The number of the read, in the order reads started (``AgentCopies/readRefs()``).
    let number: Int
    /// The commit of each local branch, by short name; `nil` when git could not list the refs.
    let localTips: [String: String]?
    /// Names the set of branches and remote branches read: two reads with one generation saw the same
    /// refs. `nil` when git could not list them.
    let generation: Int?

    /// The commit `revision` names: a local branch's tip, or the commit itself; `nil` for anything else.
    func commit(of revision: String) -> String? {
        if let tip = localTips?[revision] { return tip }
        return ParentHold.isCommit(revision) ? revision : nil
    }
}

extension ProjectStore {
    /// How many copies a pass reads at once.
    static let copyReadWidth = 4

    /// Runs `read` for each of `copies`, ``copyReadWidth`` at once: each read waits mostly on git.
    ///
    /// - Returns: The copies `read` returned true for.
    func forEachCopy(
        _ copies: [WorkspaceModel],
        _ read: @escaping @MainActor (WorkspaceModel) async -> Bool
    ) async -> Set<ObjectIdentifier> {
        await withTaskGroup(of: (ObjectIdentifier, Bool).self) { group in
            var pending = copies.makeIterator()
            func start(_ copy: WorkspaceModel) {
                group.addTask { (ObjectIdentifier(copy), await read(copy)) }
            }
            for _ in 0..<Self.copyReadWidth {
                guard let copy = pending.next() else { break }
                start(copy)
            }
            var chosen: Set<ObjectIdentifier> = []
            while let (copy, picked) = await group.next() {
                if picked { chosen.insert(copy) }
                guard !Task.isCancelled else { continue }
                if let next = pending.next() { start(next) }
            }
            return chosen
        }
    }
}
