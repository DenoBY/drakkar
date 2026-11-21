import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Rebase and Merge of a branch's menu in the title bar: the branch of the main checkout takes another one in.
extension GitFeature {
    /// The narrowest and widest the menu of one branch in the title bar may be: it fits its longest row.
    static let branchMenuWidths = Metrics.rowMenuWidth...Scale.length(360)

    /// `Rebase 'main' onto 'feature/login'` and `Merge 'feature/login' into 'main'`, in that order; none for
    /// the current branch or on a detached HEAD.
    ///
    /// A branch a workspace holds gets `Review <workspace>` in place of Merge: Review merges it into main and cleans
    /// the workspace up. Both are off, with the stop as their note, while a merge or rebase waits in the main
    /// checkout, and off without a note while git is busy.
    /// - Parameters:
    ///   - project: The branch's repository.
    ///   - ref: The branch.
    /// - Returns: The rows, empty when the branch has none.
    func integrationItems(_ project: ProjectStore, ref: BranchRef) -> [MenuItem] {
        guard !ref.isCurrent, let current = project.inProgress?.branch ?? project.main.branch else { return [] }
        let room = PopupMenu.titleRoom(inWidth: Self.branchMenuWidths.upperBound)
        let rebase = Self.integrationItem(
            icon: .rebase,
            room: room,
            title: { "Rebase '\(current)' onto '\($0)'" },
            name: ref.name,
            action: { [weak self, weak project] in
                guard let self, let project else { return }
                self.integrate(.rebase, ref.name, in: project)
            }
        )
        let merge: MenuItem
        if let workspace = project.workspaces.first(where: { $0.branch == ref.name }) {
            merge = MenuItem(
                "Review \(workspace.name)",
                icon: .review,
                hint: "Merge it into \(current) in Review, which cleans up the workspace"
            ) { [weak self, weak project] in
                guard let project else { return }
                self?.hooks?.review?(project, workspace)
            }
        } else {
            merge = Self.integrationItem(
                icon: .merge,
                room: room,
                title: { "Merge '\($0)' into '\(current)'" },
                name: ref.name,
                action: { [weak self, weak project] in
                    guard let self, let project else { return }
                    self.integrate(.merge, ref.name, in: project)
                }
            )
        }
        let git = state(of: project)
        let stop = project.inProgress
        guard stop != nil || git.isBusy || git.isCheckingOut else { return [rebase, merge] }
        return [rebase, merge].map { item in
            var item = item
            item.isEnabled = false
            if let stop {
                item.note = OperationText.shortState(stop)
                item.hint = OperationText.stoppedHint(stop)
            }
            return item
        }
    }

    /// A row whose title names `name`, cut in the middle until the whole title fits `room`; the full title is its
    /// tooltip once cut.
    private static func integrationItem(
        icon: Icon,
        room: CGFloat,
        title: (String) -> String,
        name: String,
        action: @escaping () -> Void
    ) -> MenuItem {
        let full = title(name)
        let shown = title(Self.middleCut(name, toFit: room, in: title))
        var item = MenuItem(shown, icon: icon, action: action)
        if shown != full { item.hint = full }
        return item
    }

    /// `name` with characters taken from its middle, `…` in their place, until `title(name)` fits `room` in the
    /// font of a menu row; `name` itself when it fits already.
    static func middleCut(_ name: String, toFit room: CGFloat, in title: (String) -> String) -> String {
        func fits(_ text: String) -> Bool {
            TextLabel(title(text), style: DesignTokens.Text.body).fittingWidth <= room
        }
        guard !fits(name) else { return name }
        let characters = Array(name)
        var kept = characters.count - 1
        while kept > 1 {
            let head = (kept + 1) / 2
            let cut = String(characters.prefix(head)) + "…" + String(characters.suffix(kept - head))
            if fits(cut) { return cut }
            kept -= 1
        }
        return "…"
    }

    /// Runs Merge or Rebase of a branch's menu in the corner of the status bar, then tells its outcome: a notice
    /// with View commits, the stop with Resolve in Commit, or git's refusal.
    ///
    /// - Parameters:
    ///   - mode: Merge `branch` into the main checkout's branch, or rebase that branch onto it.
    ///   - branch: The branch, as its menu names it.
    ///   - project: Its repository.
    func integrate(_ mode: PullMode, _ branch: String, in project: ProjectStore) {
        let git = state(of: project)
        guard !git.isBusy, !git.isCheckingOut, project.inProgress == nil else { return }
        git.isIntegrating = true
        let current = project.main.branch ?? "HEAD"
        let activity = Self.begin(
            mode == .merge ? "Merging \(branch) into \(current)" : "Rebasing \(current) onto \(branch)",
            of: project,
            detail: ""
        )
        let details = services(for: project).details
        Task { [weak self] in
            defer {
                git.isIntegrating = false
                activity?.end()
            }
            let outcome = await BranchIntegration.run(mode, branch, in: project, details: details)
            guard let self else { return }
            switch outcome {
            case .done(let report): self.report(report, for: project)
            case .stopped(let operation): self.post(.project(.operationStopped(operation)), category: nil, for: project)
            case .failed(let message): self.post(.message(message), category: .gitReview, for: project)
            }
            await git.log.reload()
        }
    }
}
