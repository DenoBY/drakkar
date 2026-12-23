import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The last line of the panel: the looks, the menu and the acts of ``ReviewFinishLine``.
extension ReviewPanelView: WindowAskFirstDelegate {
    func wireFooter() {
        footer.onPress = { [weak self] action in self?.perform(action) }
        footer.menuEntries = { [weak self] groups in self?.menuEntries(groups) ?? [] }
        // Merge looks off while the server does not answer; a click says why, once.
        footer.onPressWhileOff = { [weak self] in
            guard let self, footer.line?.main == .merge, let offline = screen.offline else { return }
            store.refuseMergeOffline(on: offline.name)
        }
    }

    func showFooter(_ target: WorkspaceModel, offline: OfflineMachine?) {
        let line = store.finishLine
        footer.isHidden = line == nil
        guard let line else { return }
        footer.show(
            line,
            look: look(of: line.main, target: target, offline: offline),
            besideLook: line.beside.map { look(of: $0, target: target, offline: offline) }
        )
    }

    private func look(
        of action: ReviewFinishLine.Action,
        target: WorkspaceModel,
        offline: OfflineMachine?
    ) -> ReviewFooter.Look {
        let isIdle = !store.isRunning
        // Nothing of a server that does not answer runs, and nothing waits for it: Merge, Push and Delete are off.
        let answers = offline == nil
        switch action {
        case .sendNotes:
            // Notes on a commit go now or stay: they never wait for the server.
            let waits = store.shownCommit == nil ? offline?.name : nil
            return ReviewFooter.Look(
                title: sendTitle,
                isPrimary: true,
                isEnabled: isIdle,
                toolTip: sendHint(place: store.name(of: target), waitsFor: waits)
            )
        case .merge:
            let item = screen.actions.finishItems(store, target).merge
            return ReviewFooter.Look(
                title: item.title,
                isEnabled: isIdle && answers && item.isEnabled,
                toolTip: item.hint
            )
        case .askToResolve:
            let agent = AgentKind.defaultAgent
            return ReviewFooter.Look(
                title: "Ask \(agent.mark) \(agent.name) to resolve",
                isPrimary: true,
                isEnabled: isIdle
            )
        case .resolveStop:
            let operation = store.stoppedOperation(of: target)?.operation
            return ReviewFooter.Look(
                title: "Resolve…",
                isEnabled: isIdle && !askFirst.isReading,
                toolTip: operation.map(OperationText.resolveStopHint)
            )
        case .delete:
            return ReviewFooter.Look(title: deleteTitle(target), isEnabled: answers)
        case .copyNotes: return ReviewFooter.Look(title: "Copy as markdown")
        case .openTerminal: return ReviewFooter.Look(title: "Open terminal here")
        case .clearNotes, .push, .resolveMyself, .abortStop: return ReviewFooter.Look(title: "")
        }
    }

    private func deleteTitle(_ target: WorkspaceModel) -> String {
        switch target.kind {
        case .agent: "Delete agent worktree…"
        case .external: "Delete…"
        case .main, .workspace, .inRepositoryWorkspace: "Delete workspace…"
        }
    }

    /// `Send to ✻ claude`, `Send to ✻ claude · tests` among several.
    private var sendTitle: String {
        guard let chosen = store.targetAgent else { return "" }
        let named = store.sendAgents.count > 1 ? store.sendAgents.first { $0.pane === chosen } : nil
        return "Send to \(chosen.kind.mark) " + (named?.shortLabel ?? chosen.kind.name)
    }

    private func sendHint(place: String, waitsFor server: String?) -> String? {
        guard let chosen = store.targetAgent else { return nil }
        let named = store.sendAgents.first { $0.pane === chosen }
        let waits = server.map { " · \($0) doesn't answer: they wait in its pane" } ?? ""
        return "Send the notes to \(chosen.kind.mark) \(named?.label ?? chosen.kind.name) in \(place)" + waits
    }

    private func menuEntries(_ groups: [[ReviewFinishLine.Action]]) -> [MenuEntry] {
        guard let target = store.target else { return [] }
        var entries: [MenuEntry] = []
        // Several agents can take the notes: Send names the one of them that had focus last.
        if store.sendAgents.count > 1, footer.line?.main == .sendNotes {
            entries += [.header("SEND TO")] + sendItems.map(MenuEntry.item) + [.divider]
        }
        for (index, group) in groups.enumerated() {
            if index > 0 { entries.append(.divider) }
            entries += group.map { .item(menuItem($0, target: target)) }
        }
        return entries
    }

    /// The running agents of the target, ✓ at the one Send names: a pick sends the notes to it.
    private var sendItems: [MenuItem] {
        let chosen = store.targetAgent
        // A server that does not answer tells no live status: every dot is grey.
        let answers = screen.offline == nil
        return store.sendAgents.map { agent in
            let pane = agent.pane
            var item = MenuItem(agent.label, glyph: pane.kind.mark) { [weak self, weak pane] in
                guard let pane else { return }
                self?.store.notebook.sendNotes(to: pane)
            }
            item.iconColor = pane.kind.markColor
            item.tick = pane === chosen
            let status = pane.displayStatus
            item.status = answers ? (status.isCalm ? nil : status.wordParts.word, status.dotStyle) : (nil, .quiet)
            return item
        }
    }

    private func menuItem(_ action: ReviewFinishLine.Action, target: WorkspaceModel) -> MenuItem {
        switch action {
        case .merge, .push: return finishItem(action, target: target)
        case .abortStop: return abortItem(target: target)
        case .sendNotes: return sendItem
        default: break
        }
        var item = MenuItem(menuTitle(action, target: target), icon: Self.icon(of: action)) { [weak self] in
            self?.perform(action)
        }
        if action == .delete {
            item.isDestructive = true
            item.isEnabled = screen.offline == nil
        }
        if action == .resolveMyself { item.isEnabled = !store.isRunning }
        return item
    }

    private func menuTitle(_ action: ReviewFinishLine.Action, target: WorkspaceModel) -> String {
        switch action {
        case .clearNotes: "Clear notes"
        case .resolveMyself: "Resolve myself"
        default: look(of: action, target: target, offline: nil).title
        }
    }

    private static func icon(of action: ReviewFinishLine.Action) -> Icon? {
        switch action {
        case .copyNotes: .copy
        case .clearNotes: .close
        case .openTerminal: .terminal
        case .delete: .trash
        case .resolveMyself: .pencil
        default: nil
        }
    }

    private func finishItem(_ action: ReviewFinishLine.Action, target: WorkspaceModel) -> MenuItem {
        let items = screen.actions.finishItems(store, target)
        var item = action == .merge ? items.merge : items.push
        item.isEnabled = item.isEnabled && !store.isRunning && screen.offline == nil
        return item
    }

    private var sendItem: MenuItem {
        let kind = store.targetAgent?.kind
        let notes = plural(store.notebook.notes.count, "note")
        var item = MenuItem("Send \(notes) to \(kind?.name ?? "agent")", glyph: kind?.mark) { [weak self] in
            self?.perform(.sendNotes)
        }
        if let kind { item.iconColor = kind.markColor }
        item.isEnabled = !store.isRunning
        return item
    }

    private func abortItem(target: WorkspaceModel) -> MenuItem {
        let operation = store.stoppedOperation(of: target)?.operation
        var item = MenuItem(
            operation.map(OperationText.abortTitle) ?? "Abort",
            icon: .rollback,
            hint: operation.map(OperationText.abortHint)
        ) { [weak self] in self?.perform(.abortStop) }
        item.isEnabled = !store.isRunning && !askFirst.isReading
        return item
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func perform(_ action: ReviewFinishLine.Action) {
        guard let target = store.target else { return }
        let store = store
        switch action {
        case .sendNotes: store.notebook.sendNotes()
        case .copyNotes: copyNotes()
        case .clearNotes: store.notebook.clearNotes()
        case .merge: Task { await store.finish.beginMerge(target) }
        case .push: screen.actions.finishItems(store, target).push.action?()
        case .delete: Task { await store.finish.beginDelete(target) }
        case .openTerminal: screen.project?.tabState.openShell(in: target)
        case .askToResolve:
            store.showGroupConflict(of: target)
            Task { await store.askAgentToResolve() }
        case .resolveMyself:
            store.showGroupConflict(of: target)
            Task { await store.conflicts.resolveMyself() }
        case .resolveStop:
            Task {
                if store.stoppedInTargetProject != nil {
                    await store.openTargetProjectConflicts()
                } else {
                    await store.conflicts.openConflicts(of: target)
                }
            }
        case .abortStop: abortStop(of: target)
        }
    }

    private func copyNotes() {
        guard let markdown = store.notebook.notesMarkdown else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        footer.flashCopied()
    }

    /// Abort undoes only the stop the user saw: the line's, or the one the question names.
    private func abortStop(of target: WorkspaceModel) {
        let store = store
        if let stopped = store.stoppedInTargetProject {
            askFirst.abort(
                shown: stopped.operation,
                question: { await store.targetProjectAbortQuestion() },
                abort: { await store.abortTargetProject(operation: $0) }
            )
            return
        }
        guard let shown = target.stoppedOperation else { return }
        askFirst.abort(
            shown: shown,
            question: { await store.conflicts.stoppedAbortQuestion(of: target) },
            abort: { await store.conflicts.abortStopped(target, operation: $0) }
        )
    }
}
