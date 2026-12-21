import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The actions under the diff: notes, and the ways a workspace ends; your branch has only the notes.
///
/// An agent's copy and an external worktree end only with Delete: Merge and Push are for workspaces.
final class ReviewFooter: Surface {
    let send = SendNotesButton()
    let copy = ChromeButton("Copy as markdown", style: .secondary)
    let clear = ChromeButton("Clear notes", style: .plain)
    let delete = ChromeButton("Delete workspace…", style: .plain)
    let openTerminal = ChromeButton("Open terminal here", style: .secondary)
    let split = FooterSplitButton("Merge into main…", onMain: {}, onMore: { _ in })
    let copyMain = ChromeButton("Copy notes as markdown", style: .secondary)
    let deleteMerged = ChromeButton("Delete workspace…", style: .secondary)
    /// Resolve myself and Ask the agent to resolve, after the merge of a workspace of several repositories
    /// stopped on a conflict in one of its projects.
    let resolveMine = ChromeButton("Resolve myself", style: .secondary)
    let askAgent = ChromeButton(
        "Ask \(AgentKind.defaultAgent.mark) \(AgentKind.defaultAgent.name) to resolve",
        style: .primary
    )
    /// Copy and Clear when the footer is too narrow for them.
    let more = ChromeButton(icon: .more, style: .secondary)
    private let notesLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let mergedDot = StatusDotView(.done, diameter: Metrics.dotMedium)
    private let mergedLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    /// Beside a grey Merge while a merge or rebase stopped in the workspace: `Finish or abort the merge of main
    /// first`.
    private let stoppedLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    /// Before the line of a merge of a workspace of several repositories that stopped on a conflict.
    private let stoppedDot = StatusDotView(.error, diameter: Metrics.dotMedium)
    private enum Kind { case workspace, merged, main, copy, conflict }
    private var kind = Kind.workspace
    /// Send's whole title: `Send to ✻ claude`, `Send to ✻ claude · tests` among several; a narrow footer shows `Send`.
    private var sendTitle = ""
    private static let shortSend = "Send"
    /// Measures Send's titles without touching the shown button.
    private let sendMeasure = ChromeButton("", style: .primary)
    /// What `show` asks for; `layout` hides what does not fit.
    private var showsNotesLabel = false
    private var hasNotes = false
    /// How long a copy button says Copied.
    private static let copiedFor: Duration = .milliseconds(1500)
    /// The title a button returns to, its width held while it says Copied, and the timer.
    private var flashes: [ObjectIdentifier: Flash] = [:]
    private struct Flash {
        let title: String
        let width: CGFloat
        let task: Task<Void, Never>
    }

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        clear.textColor = Theme.Color.textMuted
        delete.textColor = Theme.Color.textMuted
        for button in [copy, copyMain, deleteMerged, openTerminal, more, resolveMine] {
            button.textColor = Theme.Color.textPrimary
        }
        more.setAccessibilityLabel("More note actions")
        split.more.toolTip = "Merge or push"
        [
            notesLabel, send, copy, clear, delete, openTerminal, split, copyMain, more, mergedDot, mergedLabel,
            deleteMerged, stoppedLabel, stoppedDot, resolveMine, askAgent,
        ]
        .forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the footer of `target`; `offline` names the place's server while it does not answer and the notes Send
    /// gives wait for it.
    func show(store: ReviewStore, target: WorkspaceModel, notes: [LineNote], drafts: Int, offline: String?) {
        kind = Self.kind(of: target, store: store)
        delete.isHidden = kind != .workspace && kind != .copy
        split.isHidden = kind != .workspace
        resolveMine.isHidden = kind != .conflict
        askAgent.isHidden = kind != .conflict
        stoppedDot.isHidden = kind != .conflict
        stoppedLabel.color = kind == .conflict ? Theme.Color.textBody : Theme.Color.textMuted
        resolveMine.isEnabled = !store.isRunning
        askAgent.isEnabled = !store.isRunning
        openTerminal.isHidden = kind != .copy
        let mergedViews: [NSView] = [mergedDot, mergedLabel, deleteMerged]
        mergedViews.forEach { $0.isHidden = kind != .merged }
        switch target.kind {
        case .agent:
            delete.title = "Delete agent worktree…"
        case .external:
            delete.title = "Delete…"
        case .main, .workspace, .inRepositoryWorkspace:
            delete.title = "Delete workspace…"
        }
        // Note actions show only with notes; Send only when a running agent can take them.
        // Your branch has a footer only with notes, so its label never says "No notes yet".
        hasNotes = !notes.isEmpty
        showsNotesLabel = kind != .merged && (kind != .main || hasNotes)
        let chosen = store.targetAgent
        send.isHidden = kind == .merged || !hasNotes || chosen == nil
        notesLabel.attributedStringValue = ReviewNotesLabel.text(notes: notes, drafts: drafts)
        if let chosen {
            showSend(agents: store.sendAgents, chosen: chosen, place: store.name(of: target), offline: offline)
        }
        more.toolTip = "\(noteCopy.title), \(clear.title)"
        send.isEnabled = !store.isRunning
        let into = store.mergeTarget(of: target).name
        split.main.title = "Merge into \(into)…"
        let isGroup = store.isGroup(target)
        let block = isGroup ? store.groupMergeBlock(of: target) : target.mergeBlock
        let refusal = isGroup ? nil : store.targetMergeRefusal
        split.main.toolTip = block?.reason ?? refusal?.reason
        // Nothing of a server that does not answer runs, and nothing waits for it: Merge, Push and Delete are off.
        let answers = offline == nil
        split.main.isEnabled = !store.isRunning && block == nil && refusal == nil && answers
        delete.isEnabled = answers
        deleteMerged.isEnabled = answers
        switch block {
        case .stopped?, .stoppedIn?:
            stoppedLabel.stringValue = block?.reason ?? ""
            stoppedLabel.isHidden = kind != .workspace
        default:
            stoppedLabel.isHidden = true
        }
        split.more.isEnabled = !store.isRunning && answers
        mergedLabel.stringValue = "merged into \(into) · nothing left to merge"
        if isGroup { showGroup(store: store, target: target) }
        needsLayout = true
    }

    /// `Merge 2 projects…`, a single project's `Merge into main…`, the conflict that stopped the last merge
    /// naming its project, and what the last merge put in.
    private func showGroup(store: ReviewStore, target: WorkspaceModel) {
        let slices = store.projectsWithCommits
        if store.targetProjects.count == 1 {
            split.main.title = "Merge into \(store.projects.first?.mergeBranch ?? store.mainBranch)…"
        } else {
            split.main.title = GroupFinishTitle.merge(store.groupFinishCount)
            split.main.toolTip =
                split.main.toolTip
                ?? slices.map { "Merge \($0.facts.branch ?? "") into \($0.mergeBranch) in \($0.project.name)" }
                .joined(separator: "; ")
        }
        if let summary = store.groupMergedSummary(of: target) {
            mergedLabel.stringValue = "merged · \(summary)"
        }
        guard kind == .conflict, let conflict = store.shownGroupConflict(of: target) else { return }
        stoppedLabel.stringValue = conflict.stoppedNote
        stoppedLabel.isHidden = false
    }

    /// Send's title and tooltip: the chosen agent by its title, and the place; with several agents, its `⌄`.
    private func showSend(agents: [SendAgent], chosen: PaneModel, place: String, offline: String?) {
        let kind = chosen.kind
        let named = agents.first { $0.pane === chosen }
        send.isSplit = agents.count > 1
        sendTitle = "Send to \(kind.mark) " + (named?.shortLabel ?? kind.name)
        let waits = offline.map { " · \($0) doesn't answer: they wait in its pane" } ?? ""
        send.main.toolTip = "Send the notes to \(kind.mark) \(named?.label ?? kind.name) in \(place)" + waits
    }

    /// The copy button of the notes: Copy as markdown, or Copy notes as markdown on your branch.
    var noteCopy: ChromeButton { kind == .main ? copyMain : copy }

    private static func kind(of target: WorkspaceModel, store: ReviewStore) -> Kind {
        // A commit shown has only its notes, as your branch does: nothing of it merges or goes.
        if target.isMain || store.shownCommit != nil { return .main }
        if !store.canMerge(target) { return .copy }
        guard store.isGroup(target) else { return store.isTargetMerged ? .merged : .workspace }
        if store.groupMergedSummary(of: target) != nil { return .merged }
        if store.shownGroupConflict(of: target) != nil { return .conflict }
        return .workspace
    }

    override func layout() {
        super.layout()
        let height = ReviewMetrics.footerButtonHeight
        let gap = ReviewMetrics.footerGap
        let top = (bounds.height - height) / 2
        var x = DesignTokens.Space.s16
        var right = bounds.width - DesignTokens.Space.s16
        func left(_ view: NSView, width: CGFloat? = nil) {
            guard !view.isHidden else { return }
            let width = width ?? self.width(of: view)
            if view is TextLabel || view is StatusDotView {
                place(view, x: x, height: bounds.height, width: width)
            } else {
                view.frame = NSRect(x: x, y: top, width: width, height: height)
            }
            x += width + gap
        }
        func trailing(_ view: NSView) {
            let width = self.width(of: view)
            right -= width
            view.frame = NSRect(x: right, y: top, width: width, height: height)
            right -= gap
        }
        // The notes and their actions take what the right side leaves, giving up room step by step.
        func layoutNotes() {
            let budget = right - x
            sendMeasure.title = sendTitle
            let full = send.width(main: sendMeasure.intrinsicContentSize.width)
            sendMeasure.title = Self.shortSend
            let short = send.width(main: sendMeasure.intrinsicContentSize.width)
            let widths = ReviewFooterFit.Widths(
                label: showsNotesLabel ? notesLabel.fittingWidth : 0,
                send: send.isHidden ? nil : full,
                shortSend: short,
                copy: width(of: noteCopy),
                clear: width(of: clear),
                more: ReviewMetrics.footerButtonHeight
            )
            let fit = ReviewFooterFit.plan(budget: budget, widths: widths, hasNotes: hasNotes, gap: gap)
            notesLabel.isHidden = !showsNotesLabel || fit.label == nil
            notesLabel.toolTip = (fit.label ?? 0) < widths.label ? notesLabel.stringValue : nil
            left(notesLabel, width: fit.label ?? 0)
            let title = fit.shortSend ? Self.shortSend : sendTitle
            if send.main.title != title { send.main.title = title }
            left(send, width: fit.shortSend ? short : full)
            let other = noteCopy === copy ? copyMain : copy
            other.isHidden = true
            noteCopy.isHidden = !hasNotes || fit.folds
            clear.isHidden = !hasNotes || fit.folds
            more.isHidden = !hasNotes || !fit.folds
            left(noteCopy)
            left(clear)
            left(more, width: ReviewMetrics.footerButtonHeight)
        }
        more.isHidden = true
        switch kind {
        case .conflict:
            trailing(askAgent)
            trailing(resolveMine)
            let full = width(of: stoppedLabel)
            let dotWidth = Metrics.dotMedium + DesignTokens.Space.s6
            let shown = min(full, max(0, right - x - dotWidth))
            right -= shown
            place(stoppedLabel, x: right, height: bounds.height, width: shown)
            stoppedLabel.toolTip = shown < full ? stoppedLabel.stringValue : nil
            right -= dotWidth
            place(stoppedDot, x: right, height: bounds.height, width: Metrics.dotMedium)
            right -= gap
            layoutNotes()
        case .workspace, .copy:
            if kind == .workspace { trailing(split) }
            if !stoppedLabel.isHidden {
                // The reason gives way to the notes' label before Delete does.
                let full = width(of: stoppedLabel)
                let shown = min(full, max(0, right - x - width(of: delete) - gap))
                right -= shown
                place(stoppedLabel, x: right, height: bounds.height, width: shown)
                stoppedLabel.toolTip = shown < full ? stoppedLabel.stringValue : nil
                right -= gap
            }
            trailing(delete)
            if kind == .copy { trailing(openTerminal) }
            layoutNotes()
        case .main:
            layoutNotes()
        case .merged:
            [notesLabel, send, copy, copyMain, clear].forEach { $0.isHidden = true }
            left(mergedDot, width: Metrics.dotMedium)
            x -= gap - DesignTokens.Space.s6
            trailing(deleteMerged)
            left(mergedLabel, width: max(0, min(width(of: mergedLabel), right - x)))
        }
    }

    /// Shows the check and "Copied" on a copy button for a moment at its usual width; a second
    /// call restarts the timer.
    func flashCopied(_ button: ChromeButton) {
        let key = ObjectIdentifier(button)
        let held = flashes[key]
        held?.task.cancel()
        let title = held?.title ?? button.title
        let width = held?.width ?? button.intrinsicContentSize.width
        button.title = "Copied"
        button.icon = .check
        button.textColor = Theme.Color.statusDone
        let task = Task { [weak self, weak button] in
            try? await Task.sleep(for: Self.copiedFor)
            guard !Task.isCancelled, let self, let button else { return }
            button.title = title
            button.icon = nil
            button.textColor = Theme.Color.textPrimary
            self.flashes[key] = nil
            self.needsLayout = true
        }
        flashes[key] = Flash(title: title, width: width, task: task)
        needsLayout = true
    }

    private func width(of view: NSView) -> CGFloat {
        if let held = flashes[ObjectIdentifier(view)] { return held.width }
        if let label = view as? TextLabel { return label.fittingWidth }
        if let button = view as? ChromeButton { return button.intrinsicContentSize.width }
        return view.fittingSize.width
    }
}
