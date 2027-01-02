import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Changes panel in the right column: the copy it shows with its `+N −M`, what its changes are compared with,
/// CHANGED FILES, and the one line of the ways the work ends.
///
/// It follows the workspace selected in the sidebar; its target menu points it at another copy and moves nothing else.
final class ReviewPanelView: Surface {
    let screen: ReviewScreen
    var store: ReviewStore { screen.store }
    private let header = Surface(background: Theme.Color.surfaceSidebar)
    let chip = ReviewTargetChip()
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// Under the header while the place's server does not answer: the last known changes, Reconnect.
    private let offlineStrip = OfflineStrip()
    let compare = ReviewCompareSwitch()
    let fileList = ReviewFileList()
    let footer = ReviewFooter()
    /// `fix-reattach has no changes against main.`, centred where the files would be.
    private let emptyLine = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted).wraps()
    private let aheadHint = ReviewAheadHint()
    private var failure: EmptyStateView?
    /// Why the changes were not read, as `failure` says it.
    private var failureReason: String?
    /// Abort of a merge or rebase stopped in the workspace: the question first when it loses something.
    let askFirst = AskFirst()
    private var liftsNotices = false
    private var loop: ObservationLoop?

    init(screen: ReviewScreen) {
        self.screen = screen
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.left]
        header.dividers = [.bottom]
        counts.alignment = .right
        // swiftlint:disable:next empty_state_by_hand - one muted line in place of the files, under the switch
        emptyLine.alignment = .center
        emptyLine.isHidden = true
        aheadHint.isHidden = true
        offlineStrip.isHidden = true
        askFirst.delegate = self
        screen.fileList = fileList
        [chip, counts].forEach(header.addSubview)
        [header, offlineStrip, compare, fileList, emptyLine, aheadHint, footer].forEach(addSubview)
        chip.onPress = { [weak self] in self?.showTargets() }
        offlineStrip.onReconnect = { [weak screen] in
            guard let offline = screen?.offline else { return }
            screen?.actions.machines()?.machines.perform(.reconnect(offline.name))
        }
        wireCompare()
        wireFiles()
        wireFooter()
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func wireCompare() {
        compare.onUncommitted = { [weak self] in self?.store.compare(.uncommitted) }
        compare.onBase = { [weak self] anchor in self?.pressBase(anchor) }
        compare.onSwap = { [weak self] in self?.store.swapSides() }
        aheadHint.onShow = { [weak self] in self?.store.swapSides() }
        compare.onCloseCommit = { [weak self] in self?.store.closeCommit() }
    }

    private func wireFiles() {
        fileList.onSelect = { [weak self] path in
            guard let self else { return }
            screen.clickedFile = fileList.selectedByClick ? path : nil
            store.select(path)
        }
        fileList.onKeep = { [weak self] path in self?.store.select(path, keeps: true) }
        fileList.onEnterDiff = { [weak screen] in screen?.diffInFront?.takeKeyboard() }
        fileList.onOtherKey = { [weak screen] event in screen?.diffInFront?.handleKey(event) ?? false }
        fileList.menuEntries = { [weak self] scope in
            guard let self else { return [] }
            return ReviewTreeMenu.entries(
                scope,
                store: store,
                links: treeMenuLinks,
                keymap: screen.keymap,
                rollbackRefusal: screen.offline?.refusal
            )
        }
        fileList.keymap = { [weak screen] in screen?.keymap ?? [:] }
        fileList.onTreeCommand = { [weak self] command, scope in
            guard let self else { return }
            ReviewTreeMenu.perform(command, scope, store: store, window: window)
        }
        fileList.onRollback = { [weak self] scope in
            // The rollback runs on the place's server: nothing goes back while it does not answer.
            guard let self, screen.offline == nil else { return }
            Task { [store] in await store.beginRollback(scope) }
        }
        fileList.onUnversionedFold = { [weak self] group, isOpen in
            self?.store.changes?.setUnversionedOpen(isOpen, group: group)
        }
        fileList.onAgentFilesFold = { [weak self] isOpen in self?.store.changes?.setAgentFilesOpen(isOpen) }
        fileList.onCarryAgentFiles = { [weak self] in
            guard let self else { return }
            Task { [store] in await store.carryAgentFiles() }
        }
        fileList.onProjectBase = { [weak self] prefix, anchor in
            Task { await self?.showBaseMenu(from: anchor, project: prefix) }
        }
        fileList.projectPicker.onPress = { [weak self] in self?.showProjectMenu() }
    }

    // MARK: - Render

    private func render() {
        guard let project = screen.project, let changes = store.changes else {
            [chip, counts, compare, fileList, footer, emptyLine, aheadHint].forEach { $0.isHidden = true }
            return
        }
        let target = changes.copy
        let offline = screen.offline
        [chip, counts].forEach { $0.isHidden = false }
        var look = ReviewTargetLook(target, in: project)
        look.useCounts(of: store)
        showChip(target, look: look, in: project, offline: offline)
        counts.attributedStringValue = look.counts(font: DesignTokens.Text.monoSmall.nsFont)
        counts.isHidden = changes.loadError != nil
        showOffline(offline, of: target, in: project)
        showCompare(changes)
        showFiles(changes)
        showFooter(target, offline: offline)
        showEmpty(changes)
        if isShownInWindow { changes.reloadWhenChanged() }
        needsLayout = true
    }

    private func showChip(
        _ target: WorkspaceModel,
        look: ReviewTargetLook,
        in project: ProjectStore,
        offline: OfflineMachine?
    ) {
        let status = target.isMain ? project.mainStatus : project.status(of: target)
        // An agent's copy names the copy it was made from; a child workspace its parent, `in login-redirect`,
        // whoever made it.
        let madeFrom =
            target.ownerName != nil
            ? target.parentPath.flatMap(project.workspace(at:)) : project.mergeParent(of: target)
        var shown = ReviewTargetChip.Look(
            name: look.name,
            dot: look.dot,
            word: status.dotTip(unseen: nil),
            madeFrom: madeFrom.map { "in " + store.name(of: $0) },
            isAgentCopy: target.ownerName != nil,
            fullName: store.name(of: target)
        )
        if store.isGroup(target), store.shownGroupConflict(of: target) != nil {
            // Until the conflict is resolved, the stopped merge outweighs the agent's word.
            (shown.dot, shown.word) = (.error, "merge stopped")
        }
        if offline != nil {
            // What the agent did last, greyed: the server tells nothing new meanwhile.
            (shown.dot, shown.word) = (.quiet, offlineWord(of: target, in: project))
        }
        let copy: MarkedThing = target.isMain ? .branch(project.project.root.path) : .workspace(target.path.path)
        chip.show(shown, machine: screen.actions.machines()?.machine(of: copy))
    }

    /// `offline · was working`.
    private func offlineWord(of target: WorkspaceModel, in project: ProjectStore) -> String {
        let note = project.note(for: target)
        return note.isEmpty ? "offline" : "offline · was \(note)"
    }

    private func showOffline(_ machine: OfflineMachine?, of target: WorkspaceModel, in project: ProjectStore) {
        offlineStrip.isHidden = machine == nil
        guard let machine else { return }
        let word = offlineWord(of: target, in: project)
        offlineStrip.show(lead: machine.lead, rest: word)
        offlineStrip.toolTip =
            "The last known changes. Notes can be written; they go to the agent when \(machine.name) is back. "
            + "Merge and Push wait for the connection."
    }

    private func showCompare(_ changes: ReviewChanges) {
        let label = store.compareLabel
        // Without a base there is nothing but uncommitted changes to show.
        compare.isHidden = label == nil && changes.commit == nil
        if let commit = changes.commit {
            // The commit's chip stands in for the switch until its ×.
            compare.showCommit(commit, against: store.shownCommitParent)
        } else if var label {
            let names = label.opensBaseList ? label.names : label.hint
            label.hint = [names, store.aheadHint].compactMap(\.self).joined(separator: "\n")
            compare.show(store.comparison, label: label)
        }
    }

    private func showFiles(_ changes: ReviewChanges) {
        // A commit is one project's: the picker goes with the project rows.
        let picks = changes.showsProjects && changes.commit == nil
        fileList.projectPicker.isHidden = !picks
        if picks {
            let name = changes.places.first { $0.prefix == changes.shownProject }?.name ?? "All projects"
            fileList.projectPicker.title = name
            fileList.projectPicker.setAccessibilityLabel("Project: \(name)")
        }
        var noteCounts: [String: Int] = [:]
        for note in store.notebook.notes { noteCounts[note.note.path, default: 0] += 1 }
        let drafts = store.notebook.drafts.mapValues { "Unsaved note on " + ReviewDiffTabView.caption(of: $0) }
        let agentFiles = changes.agentFiles
        let selected = store.selectedPath
        fileList.showAgentFiles(
            agentFiles.files,
            conflicts: Set(agentFiles.conflicts.keys),
            unreadable: agentFiles.unreadable,
            failed: agentFiles.failure != nil,
            selected: selected,
            notes: noteCounts,
            drafts: drafts,
            isOpen: changes.isAgentFilesOpen
        )
        fileList.show(
            changes.files,
            projects: store.treeProjects,
            tracked: store.groups.tracked.count,
            selected: selected,
            notes: noteCounts,
            drafts: drafts,
            openUnversioned: changes.openUnversioned,
            isLoading: changes.isLoading
        )
    }

    private func showEmpty(_ changes: ReviewChanges) {
        let reason = changes.loadError
        if reason != failureReason {
            failureReason = reason
            failure?.removeFromSuperview()
            failure = reason.map { EmptyStateView(title: "Changes not read", message: $0) }
            failure.map(addSubview)
        }
        let isEmpty =
            changes.files.isEmpty && changes.agentFiles.files.isEmpty && changes.agentFiles.failure == nil
            && !changes.isLoading
        let ahead = store.aheadOfCopy
        if let ahead { aheadHint.show(ahead) }
        aheadHint.isHidden = ahead == nil
        emptyLine.stringValue = emptyReason(changes)
        emptyLine.isHidden = !isEmpty || reason != nil || ahead != nil
        fileList.isHidden = isEmpty || reason != nil
    }

    private func emptyReason(_ changes: ReviewChanges) -> String {
        let target = changes.copy
        let name = store.name(of: target)
        if let commit = changes.commit { return "\(GitText.short(commit.hash)) changes no files." }
        if changes.branch != nil, let sides = store.compareLabel?.sides {
            return "\(sides.shown) has no changes against \(sides.other)."
        }
        if target.isMerged && !target.isMain {
            // Each project of a workspace of several went into its own branch: `main and develop`.
            var branches: [String] = []
            for slice in changes.projects where !branches.contains(slice.mergeBranch) {
                branches.append(slice.mergeBranch)
            }
            let into =
                store.isGroup(target) && !branches.isEmpty
                ? branches.joined(separator: " and ") : store.mergeTarget(of: target).name
            return "Everything in \(name) is in \(into) now."
        }
        // A project picked among several has no changes of its own: it is the one named.
        let shown = changes.places.first { $0.prefix == changes.shownProject }?.name ?? name
        guard changes.comparison == .sinceBase else { return "\(shown) has no uncommitted changes." }
        let base = changes.compareBase ?? (changes.showsProjects ? "its bases" : store.mainBranch)
        return "\(shown) has no changes against \(base)."
    }

    // MARK: - Window

    private var isShownInWindow: Bool {
        window != nil && !isHiddenOrHasHiddenAncestor
    }

    override func viewDidHide() {
        super.viewDidHide()
        liftNotices()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        store.followShownCopy()
        store.changes?.reloadWhenChanged()
        liftNotices()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        // A closed project takes the view out of the window: the lift must not outlive the line.
        if newWindow !== window, liftsNotices, let window, let host = OverlayHost.of(window) {
            host.noticeLift = 0
            liftsNotices = false
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard isShownInWindow else { return }
        store.followShownCopy()
        store.changes?.reloadWhenChanged()
    }

    /// Keeps the notices above the last line while it is under them: with Ask below the panel they stay in the corner.
    private func liftNotices() {
        guard let window, let host = OverlayHost.of(window) else { return }
        let isUnderNotices = convert(bounds, to: nil).minY <= host.noticeBase
        if !footer.isHidden && isShownInWindow && isUnderNotices {
            host.noticeLift = ReviewMetrics.footerHeight
            liftsNotices = true
        } else if liftsNotices {
            host.noticeLift = 0
            liftsNotices = false
        }
    }

    override func layout() {
        super.layout()
        typealias Dims = ReviewMetrics
        liftNotices()
        // Its divider takes the first point.
        let left: CGFloat = 1
        let width = max(0, bounds.width - left)
        header.frame = NSRect(x: left, y: 0, width: width, height: Dims.panelHeaderHeight)
        layoutHeader(width: width)
        var top = Dims.panelHeaderHeight
        if !offlineStrip.isHidden {
            let height = offlineStrip.height(forWidth: width)
            offlineStrip.frame = NSRect(x: left, y: top, width: width, height: height)
            top += height
        }
        if !compare.isHidden {
            let room = max(0, width - Dims.compareSide * 2)
            compare.frame = NSRect(
                x: left + Dims.compareSide,
                y: top + Dims.compareTop,
                width: min(room, compare.commitWidth ?? room),
                height: compare.size.height
            )
            top = compare.frame.maxY + Dims.compareBottom
        }
        let footerHeight = footer.isHidden ? 0 : Dims.footerHeight
        footer.frame = NSRect(x: left, y: bounds.height - footerHeight, width: width, height: footerHeight)
        let body = NSRect(x: left, y: top, width: width, height: max(0, bounds.height - footerHeight - top))
        fileList.frame = body
        failure?.frame = body
        let textWidth = max(0, width - Metrics.sidebarPadding * 2)
        let textHeight = emptyLine.fittingHeight(width: textWidth)
        emptyLine.frame = NSRect(
            x: left + Metrics.sidebarPadding,
            y: body.minY + max(0, (body.height - textHeight) / 2),
            width: textWidth,
            height: textHeight
        )
        let hintHeight = aheadHint.height(forWidth: textWidth)
        aheadHint.frame = NSRect(
            x: left + Metrics.sidebarPadding,
            y: body.minY + max(0, (body.height - hintHeight) / 2),
            width: textWidth,
            height: hintHeight
        )
    }

    private func layoutHeader(width: CGFloat) {
        let height = header.bounds.height - 1
        let countsWidth = counts.isHidden ? 0 : counts.fittingWidth
        let countsX = width - DesignTokens.Space.s12 - countsWidth
        place(counts, x: countsX, height: height, width: countsWidth)
        let x = DesignTokens.Space.s8
        let room = countsX - DesignTokens.Space.s8 - x
        let chipHeight = ReviewMetrics.targetChipHeight
        chip.frame = NSRect(
            x: x,
            y: (height - chipHeight) / 2,
            width: max(0, min(chip.fittingWidth, room)),
            height: chipHeight
        )
    }

    private var treeMenuLinks: ReviewTreeMenu.Links {
        ReviewTreeMenu.Links(
            openFile: { [weak screen] url in screen?.actions.openFile(url, nil) },
            window: { [weak self] in self?.window },
            askAbout: { [weak screen] path in
                guard let project = screen?.project, let target = screen?.store.target else { return }
                project.shownStore.askInPanel(about: AskCode(path: path), in: target.path)
            }
        )
    }
}
