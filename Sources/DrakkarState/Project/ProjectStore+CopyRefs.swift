import DrakkarCore
import DrakkarServices
import Foundation

/// The refs that one read of copies' work shares: one `git for-each-ref` for all of them.
struct CopyRefs {
    /// The number of the read, in the order reads started (``ProjectStore/refsReads``).
    let number: Int
    /// The commit of each local branch, by short name; `nil` when git could not list the refs.
    let localTips: [String: String]?
    /// Names the set of branches and remote branches read: two reads with one generation saw the same
    /// refs. `nil` when git could not list them.
    let generation: Int?

    /// The commit `revision` names: a local branch's tip, or the commit itself; `nil` for anything else.
    func commit(of revision: String) -> String? {
        if let tip = localTips?[revision] { return tip }
        return ProjectStore.isCommit(revision) ? revision : nil
    }
}

extension ProjectStore {
    /// How many copies a pass reads at once.
    static let copyReadWidth = 4

    /// Lists the refs once for the copies whose work is read next.
    func readCopyRefs() async -> CopyRefs {
        refsReads += 1
        let number = refsReads
        guard let refs = try? await services.git.refs(in: project.root) else {
            return CopyRefs(number: number, localTips: nil, generation: nil)
        }
        // Tags are left out: no count of a copy's work depends on them.
        let tips = refs.filter { $0.kind != .tag }.map { "\($0.fullName) \($0.target)" }
        if tips != branchTips.tips { branchTips = (tips, branchTips.generation + 1) }
        let local = refs.filter { $0.kind == .local }.map { ($0.name, $0.target) }
        return CopyRefs(
            number: number,
            localTips: Dictionary(local, uniquingKeysWith: { first, _ in first }),
            generation: branchTips.generation
        )
    }

    /// Counts the commits of `branch` that no other branch or remote branch has, in `folder`.
    ///
    /// The count depends on the refs alone, so it is kept by their generation and asked again only once
    /// any branch or remote branch moved.
    func uniqueCommits(of branch: String, in folder: URL, refs: CopyRefs) async throws -> Int {
        let generation = refs.generation
        if let generation, uniqueCommitCounts.generation == generation, let known = uniqueCommitCounts.counts[branch] {
            return known
        }
        let count = try await services.git.uniqueCommits(branches: [branch], in: folder)
        if let generation {
            if generation > uniqueCommitCounts.generation { uniqueCommitCounts = (generation, [:]) }
            // A count made with older refs than the kept ones is not kept.
            if generation == uniqueCommitCounts.generation { uniqueCommitCounts.counts[branch] = count }
        }
        return count
    }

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
