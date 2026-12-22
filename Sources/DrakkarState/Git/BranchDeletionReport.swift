import DrakkarModel

/// What the notice after deleting branches, or after its Undo failed, says, on its card and in its banner.
package struct BranchDeletionReport: Sendable, Equatable {
    package var tone: NoticeMessage.Tone
    package var title: String
    /// Muted lines: what went and the branches kept.
    package var detail: String?
    /// Red lines: what git refused, a line per branch.
    package var alert: String?

    package var words: NoticeWords { NoticeWords(title, detail, alert: alert) }

    /// Words what a deletion did: `Deleted 6 branches`, how they went and what stayed.
    package init(result: BranchDeletionResult, leavingOut shownProject: String? = nil) {
        let name = { (item: BranchDeletionPlan.Item) in
            item.key.project == shownProject
                ? item.ref.name : BranchDeletionQuestion.name(of: item.key, item.ref)
        }
        let deleted = result.deleted
        let failures = result.failureLines
        alert = failures.isEmpty ? nil : failures.joined(separator: "\n")
        var lines: [String] = []
        if let first = deleted.first {
            tone = failures.isEmpty ? .done : .waiting
            title =
                deleted.count == 1
                ? "Deleted \(name(first))"
                : "Deleted \(BranchDeletionQuestion.branches(deleted.count))"
            if let how = Self.how(deleted, plan: result.plan) { lines.append(how) }
        } else if failures.isEmpty {
            tone = .waiting
            title = "Nothing deleted"
        } else {
            tone = .error
            let refused = result.failures[0].item
            title =
                failures.count == 1
                ? "Could not delete \(name(refused))"
                : "Could not delete \(BranchDeletionQuestion.branches(failures.count))"
        }
        if let kept = result.keptLine { lines.append(kept) }
        detail = lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Words a failed Undo: what git refused; `nil` when every branch came back.
    package init?(restore: BranchRestoreResult) {
        let failures = restore.failureLines
        guard !failures.isEmpty else { return nil }
        tone = .error
        title = "Could not bring back \(BranchDeletionQuestion.branches(failures.count))"
        detail = nil
        alert = failures.joined(separator: "\n")
    }

    /// How the deleted branches went: `4 local, 2 on origin. Undo brings back the local ones.`, `Deleted on
    /// origin.`, `All were merged into main.`; `nil` when unmerged local work went, which the question told.
    private static func how(_ deleted: [BranchDeletionPlan.Item], plan: BranchDeletionPlan) -> String? {
        let remotes = deleted.filter { $0.remote != nil }
        let locals = deleted.count - remotes.count
        let remote = BranchDeletionQuestion.remoteName(of: remotes)
        if !remotes.isEmpty {
            return locals > 0
                ? "\(locals) local, \(remotes.count) on \(remote). Undo brings back the local ones."
                : "Deleted on \(remote)."
        }
        let unmerged = Set(plan.unmerged.map(\.key))
        guard !deleted.contains(where: { unmerged.contains($0.key) }) else { return nil }
        let merges = Set(deleted.compactMap(\.merge))
        var into: String?
        if merges.count == 1, let merge = merges.first {
            switch merge {
            case .intoHead: into = plan.head ?? "HEAD"
            case .intoUpstream(let upstream): into = upstream.isEmpty ? nil : upstream
            }
        }
        let subject = deleted.count == 1 ? "It was" : "All were"
        return into.map { "\(subject) merged into \($0)." } ?? "\(subject) merged."
    }
}
