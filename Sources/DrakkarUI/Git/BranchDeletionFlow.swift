import AppKit
import DrakkarCore
import DrakkarState

/// Delete for branches picked in the Git log's tree or the branch menu: merged local ones go at once, a
/// question comes first when local work or a remote branch goes, then `Deleted 6 branches` with Undo for
/// the local ones.
@MainActor
struct BranchDeletionFlow {
    /// The Git log the branches are of.
    let log: GitLogStore
    /// Shows the question as a Git dialog of the project; false when another one is open, and it is not shown.
    let present: (DialogView) -> Bool
    /// Tells the project its Git dialog closed.
    let dismissed: () -> Void
    /// The window for the notices, looked up when each shows: the project may have moved to another tab.
    let noticeWindow: () -> NSWindow?

    /// Deletes the branches of `plan` now, or once the question about them is agreed to.
    ///
    /// - Parameters:
    ///   - plan: The branches to delete.
    ///   - asking: Asks even when `plan` would not, as the item picked promised a question.
    func run(_ plan: BranchDeletionPlan, asking: Bool = false) {
        guard !plan.going.isEmpty else { return }
        Task {
            guard plan.asks || asking else {
                await delete(plan)
                return
            }
            let lost = await log.lostCommits(of: plan)
            ask(plan, lost: lost)
        }
    }

    /// Shows the question, asked only when work or a remote branch goes; ⌘Return deletes, Return alone does not.
    private func ask(_ plan: BranchDeletionPlan, lost: [BranchKey: Int]) {
        let parts = BranchDeletionDialog(question: BranchDeletionQuestion(plan: plan, lost: lost))
        let dialog = parts.dialog
        let dismissed = self.dismissed
        let close = { [weak dialog] in
            dialog?.close()
            dismissed()
        }
        parts.cancel.onPress = close
        dialog.onCancel = close
        let confirm = {
            close()
            Task { await delete(plan) }
        }
        parts.confirm.onPress = confirm
        dialog.onDefault = confirm
        _ = present(dialog)
    }

    /// Deletes and tells what went; a deletion while another or an Undo runs is ignored.
    private func delete(_ plan: BranchDeletionPlan) async {
        guard let result = await log.deleteBranches(plan), let window = noticeWindow() else { return }
        let report = BranchDeletionReport(result: result)
        weak var shown: NoticeView?
        let close = { shown?.close() }
        let log = self.log
        let noticeWindow = self.noticeWindow
        var links: [NoticeLink] = []
        if let undo = result.undo {
            // The notice stays while an Undo is ignored, as another deletion runs, so it can be clicked again.
            links.append(
                NoticeLink("Undo", closesNotice: false) { [weak log] in
                    Task {
                        guard let log, let restored = await log.undoDeletion(undo) else { return }
                        close()
                        guard let failed = BranchDeletionReport(restore: restored), let window = noticeWindow() else {
                            return
                        }
                        failed.notice(links: []).show(in: window)
                    }
                }
            )
        }
        let notice = report.notice(links: links)
        notice.pausesOnHover = !links.isEmpty
        shown = notice
        notice.show(in: window, lifetime: links.isEmpty ? Metrics.noticeLifetime : ReviewMetrics.undoNoticeLifetime)
    }
}

/// What the notice after deleting branches, or after its Undo failed, says.
struct BranchDeletionReport: Equatable {
    var dot: DotStyle
    var title: String
    /// Muted lines: what went and the branches kept.
    var detail: String?
    /// Red lines: what git refused, a line per branch.
    var alert: String?

    /// Words what a deletion did: `Deleted 6 branches`, how they went and what stayed.
    init(result: BranchDeletionResult) {
        let deleted = result.deleted
        let failures = result.failureLines
        alert = failures.isEmpty ? nil : failures.joined(separator: "\n")
        var lines: [String] = []
        if let first = deleted.first {
            dot = failures.isEmpty ? .done : .waiting
            title =
                deleted.count == 1
                ? "Deleted \(BranchDeletionQuestion.name(of: first.key, first.ref))"
                : "Deleted \(BranchDeletionQuestion.branches(deleted.count))"
            if let how = Self.how(deleted, plan: result.plan) { lines.append(how) }
        } else if failures.isEmpty {
            dot = .waiting
            title = "Nothing deleted"
        } else {
            dot = .error
            title =
                failures.count == 1
                ? "Could not delete \(BranchDeletionQuestion.name(of: result.failures[0].item.key, result.failures[0].item.ref))"
                : "Could not delete \(BranchDeletionQuestion.branches(failures.count))"
        }
        if let kept = result.keptLine { lines.append(kept) }
        detail = lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Words a failed Undo: what git refused; `nil` when every branch came back.
    init?(restore: BranchRestoreResult) {
        let failures = restore.failureLines
        guard !failures.isEmpty else { return nil }
        dot = .error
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

    /// The notice with `links` after its lines.
    func notice(links: [NoticeLink]) -> NoticeView {
        NoticeView(mark: .dot(dot), title: title, detail: detail, links: links, alert: alert)
    }
}

extension GitFeature {
    /// Deletes the branches of `plan`, picked in the tree of `log` or in a branch menu.
    ///
    /// Merged local branches go at once, the others once the question about them, a Git dialog of the log's
    /// project, is agreed to.
    ///
    /// - Parameters:
    ///   - plan: The branches to delete.
    ///   - log: The Git log they are of.
    ///   - asking: Asks even when `plan` would not, as the item picked promised a question.
    func deleteBranches(_ plan: BranchDeletionPlan, in log: GitLogStore, asking: Bool = false) {
        guard let project = log.project else { return }
        BranchDeletionFlow(
            log: log,
            present: { [weak self, weak project] dialog in
                guard let self, let project else { return false }
                return self.present(dialog, for: project)
            },
            dismissed: { [weak self, weak project] in
                guard let self, let project else { return }
                self.dismissed(project)
            },
            noticeWindow: { [weak self, weak project] in
                guard let self, let project else { return nil }
                return self.noticeWindow(for: project)
            }
        )
        .run(plan, asking: asking)
    }
}
