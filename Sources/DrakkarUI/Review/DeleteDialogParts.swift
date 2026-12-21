import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

enum DeleteDialogWords {
    static let workTick = "Delete this work too"
    static let workHint = "Without the tick nothing is deleted: Delete stays off."
    static let keptBranchHint = "Off: git branch -d only, which keeps a branch that is not merged."
    static let lostTitle = "LOST WITH IT"
    static let teardown = "teardown runs when Undo is over"
    static let missingFolder = "already gone · git's entry"
    static let branchDeletedWithCommits = "deleted with its commits"

    static func title(of tick: DeleteConsent.BranchTick, worktreeNoun: String) -> String {
        let lost = tick.commits > 0 ? " and lose " + plural(tick.commits, "commit", "commits") : ""
        switch tick.scope {
        case .worktree(let copyBranches) where copyBranches > 0:
            return "Delete the branches too: the \(worktreeNoun)'s and "
                + plural(copyBranches, "agent copy's", "agent copies'")
        case .worktree:
            return "Delete the branch too" + lost
        case .everyProject:
            return "Delete the branches too" + lost
        }
    }

    static func hint(of tick: DeleteConsent.BranchTick, isOn: Bool) -> String {
        guard isOn else { return keptBranchHint }
        switch tick.scope {
        case .everyProject:
            return "git branch -D in every project."
        case .worktree:
            return tick.commits > 0
                ? "git branch -D: the " + plural(tick.commits, "commit is", "commits are")
                    + " on no other branch and not on origin."
                : "git branch -D: its commits stay on other branches or on origin."
        }
    }

    static func uncommitted(in entry: RemovalSummary.Entry) -> String {
        plural(entry.uncommittedFiles, "uncommitted file", "uncommitted files")
            + " in \(entry.worktree.lastPathComponent)"
    }

    static func lostCommits(in entry: RemovalSummary.Entry) -> String {
        let place = entry.branch == nil ? " — detached, on no branch" : " — on no other branch"
        return plural(entry.lostCommits, "commit", "commits") + " only in \(entry.worktree.lastPathComponent)" + place
    }

    static func stopped(pid: Int32) -> String {
        "left by an agent · stopped first (pid \(pid))"
    }

    static func mergedBranch(into base: String, isKept: Bool) -> String {
        "merged into \(base) · " + (isKept ? "kept" : "deleted")
    }
}

enum DeleteDialogParts {
    static func ticks(
        of consent: DeleteConsent,
        worktreeNoun: String,
        onChange: @escaping (DeleteConsent.Tick, Bool) -> Void
    ) -> [StackBody.Item] {
        var items: [StackBody.Item] = []
        func add(_ tick: Checkbox, as kind: DeleteConsent.Tick, gap: CGFloat, hint: String) {
            tick.onChange = { onChange(kind, $0) }
            items.append(.init(view: tick, gapBefore: gap, height: ReviewMetrics.checkboxRow))
            items.append(
                .init(
                    view: DialogParts.note(hint),
                    gapBefore: DesignTokens.Space.s2,
                    indent: ReviewMetrics.checkboxHint
                )
            )
        }
        if consent.needsWorkTick {
            add(
                Checkbox(DeleteDialogWords.workTick, isOn: consent.losesWork, font: Typography.row),
                as: .work,
                gap: DesignTokens.Space.s8,
                hint: DeleteDialogWords.workHint
            )
        }
        if let branch = consent.branchTick {
            add(
                Checkbox(
                    DeleteDialogWords.title(of: branch, worktreeNoun: worktreeNoun),
                    note: branch.branch,
                    isOn: consent.losesBranch,
                    font: Typography.row
                ),
                as: .branch,
                gap: DesignTokens.Space.s12,
                hint: DeleteDialogWords.hint(of: branch, isOn: consent.losesBranch)
            )
        }
        return items
    }

    static func lostList(_ rows: [NSView]) -> [StackBody.Item] {
        guard !rows.isEmpty else { return [] }
        let list = DialogBox(padding: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0))
        list.background = nil
        list.border = nil
        list.set(rows.map { ($0, ReviewMetrics.lostRow) })
        return [
            .init(
                view: DialogParts.caps(DeleteDialogWords.lostTitle),
                gapBefore: DesignTokens.Space.s12,
                height: ReviewMetrics.sectionTitleHeight
            ),
            .init(view: list, gapBefore: DesignTokens.Space.s6),
        ]
    }

    static func warningPart() -> BoxRow.Part {
        .init(
            view: PathIconView(Icon.warning.pathData, size: ReviewMetrics.dialogIcon, color: Theme.Color.statusWaiting),
            width: ReviewMetrics.iconColumn
        )
    }

    static func box(_ rows: [NSView]) -> DialogBox {
        let box = DialogBox(padding: ReviewMetrics.removedBoxInsets)
        box.set(rows.map { ($0, ReviewMetrics.boxRow) })
        return box
    }

    static func row(_ icon: NSView, _ name: String, _ detail: String, color: RGBA) -> NSView {
        let label = TextLabel(name, font: ReviewType.mono12, color: Theme.Color.textPrimary)
        label.lineBreakMode = .byTruncatingMiddle
        return BoxRow([
            .init(view: icon, width: ReviewMetrics.iconColumn),
            .init(view: label, stretches: true),
            .init(view: TextLabel(detail, style: DesignTokens.Text.small, color: color)),
        ])
    }

    static func icon(_ icon: Icon) -> IconView {
        IconView(icon, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted)
    }

    static func stoppedRow(_ process: (pid: Int32, name: String)) -> NSView {
        row(icon(.terminal), process.name, DeleteDialogWords.stopped(pid: process.pid), color: Theme.Color.textMuted)
    }

    static func teardownRow(_ teardown: String) -> NSView {
        row(icon(.terminal), teardown, DeleteDialogWords.teardown, color: Theme.Color.textMuted)
    }
}
