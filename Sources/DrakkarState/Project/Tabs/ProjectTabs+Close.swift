import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectTabs {
    // MARK: - Closing

    /// Closes the focused pane (⌘W); the last pane closes its tab.
    ///
    /// A working agent asks with the close dialog; a shell pane with a program in front of the
    /// shell asks "Close the pane?". While a question is open, ⌘W does nothing: the key that raised
    /// it does not answer it.
    ///
    /// - Parameter foreground: What runs in the focused pane's terminal.
    package func requestCloseFocusedPane(_ foreground: PaneForeground) {
        guard delegate?.dialog == nil, let tab = model.activeTab else { return }
        guard let pane = tab.focusedPane else {
            requestClose(tab)
            return
        }
        let isAlone = tab.orderedPanes.count == 1
        if pane.kind.isAgent, pane.displayStatus.isBusy {
            if isAlone {
                requestClose(tab)
            } else if askBeforeClosingWorkingAgent {
                delegate?.dialog = .close(CloseRequest(tabIDs: [tab.id], paneID: pane.id))
            } else {
                removePane(pane, from: tab)
            }
            return
        }
        let isShell = pane.kind == .shell || pane.isInShell
        if isShell, askBeforeClosingRunningPane, let program = runningProgram(foreground) {
            delegate?.dialog = .closePane(PaneCloseRequest(tabID: tab.id, paneID: pane.id, program: program.name))
            return
        }
        if isAlone { requestClose(tab) } else { removePane(pane, from: tab) }
    }

    /// The command line "Close the pane?" names; `nil` for the generic sentence: the pid is
    /// unknown, unreadable, or the shell itself runs a builtin, a loop or a function.
    private func programName(_ pid: Int32?) -> String? {
        guard let pid, !model.services.commandLines.isSessionShell(pid) else { return nil }
        return model.services.commandLines.arguments(of: pid).flatMap { ProcessArguments.commandLine($0) }
    }

    /// The program in front of a shell; `nil` while the shell waits at its prompt.
    private func runningProgram(_ foreground: PaneForeground?) -> ShellProgram? {
        switch foreground {
        case .program(let pid): ShellProgram(name: programName(pid))
        case .serverProgram(let line): ShellProgram(name: line)
        case .prompt, nil: nil
        }
    }

    /// Applies the answer of "Close the pane?": closes the pane and stops its program, or keeps it.
    ///
    /// - Parameters:
    ///   - close: True for Close, false for Cancel.
    ///   - dontAskAgain: From now on ⌘W closes such panes without asking.
    package func answerClosePane(close: Bool, dontAskAgain: Bool = false) {
        guard case .closePane(let request) = delegate?.dialog else { return }
        delegate?.dialog = nil
        guard close else { return }
        if dontAskAgain { app?.settingsApp.stopAskingBeforeClosingPane() }
        guard let tab = model.tab(id: request.tabID), let pane = tab.panes[request.paneID] else { return }
        if tab.orderedPanes.count == 1 {
            self.close(tab, answer: .stop)
        } else {
            removePane(pane, from: tab)
        }
    }

    /// Closes a tab (× on it, Close tab), asking first when its agent is busy or programs run in
    /// its shells.
    ///
    /// A busy agent asks with the close dialog only: it is about the whole tab already.
    ///
    /// - Parameters:
    ///   - tab: The tab to close.
    ///   - foregrounds: What runs in the terminals of its panes, by pane id; a pane left out is at
    ///     the prompt.
    package func requestClose(_ tab: TabModel, foregrounds: [UUID: PaneForeground] = [:]) {
        if tab.isBusy {
            if askBeforeClosingWorkingAgent {
                delegate?.dialog = .close(CloseRequest(tabIDs: [tab.id]))
            } else {
                close(tab, answer: .keepRunning)
            }
            return
        }
        if askBeforeClosingRunningPane, let programs = runningPrograms(in: tab, foregrounds: foregrounds) {
            delegate?.dialog = .closeTabs(TabCloseRequest(tabs: [programs], origin: .tab, then: nil))
            return
        }
        close(tab, answer: .stop)
    }

    /// Finds the programs running in front of the shells of a tab.
    ///
    /// - Parameters:
    ///   - tab: The tab to look in.
    ///   - foregrounds: What runs in the terminals of its panes, by pane id.
    /// - Returns: The programs, or `nil` when none runs.
    package func runningPrograms(in tab: TabModel, foregrounds: [UUID: PaneForeground]) -> TabPrograms? {
        var programs = TabPrograms(tabID: tab.id, names: [], unnamed: 0)
        for pane in tab.orderedPanes where pane.kind == .shell || pane.isInShell {
            guard let program = runningProgram(foregrounds[pane.id]) else { continue }
            if let name = program.name { programs.names.append(name) } else { programs.unnamed += 1 }
        }
        return programs.names.isEmpty && programs.unnamed == 0 ? nil : programs
    }

    /// Whether closing a tab with a working agent asks first (Settings › General › Close tab).
    var askBeforeClosingWorkingAgent: Bool {
        app?.settings.askBeforeClosingWorkingAgent ?? true
    }

    /// Whether closing a pane or tab with a running program asks first (Settings › General › Close pane).
    package var askBeforeClosingRunningPane: Bool {
        app?.settings.askBeforeClosingRunningPane ?? true
    }

    /// Closes every open tab of the project's strip but `tab`, those of its other places too.
    ///
    /// Idle ones close at once, those with running programs and busy ones after their questions, the programs' first.
    /// The questions are this place's, the one on show.
    ///
    /// - Parameters:
    ///   - tab: The tab that stays.
    ///   - foregrounds: What runs in the terminals of the panes, by pane id.
    package func closeOtherTabs(than tab: TabModel, foregrounds: [UUID: PaneForeground] = [:]) {
        let others = (delegate?.strip.tabs ?? []).filter { $0.tab !== tab }
        let askAgent = askBeforeClosingWorkingAgent
        let busy = others.map(\.tab).filter(\.isBusy)
        let running =
            askBeforeClosingRunningPane
            ? others.filter { !$0.tab.isBusy }.compactMap {
                $0.store.tabState.runningPrograms(in: $0.tab, foregrounds: foregrounds)
            }
            : []
        let asked = Set(running.map(\.tabID))
        for other in others where (!other.tab.isBusy || !askAgent) && !asked.contains(other.tab.id) {
            other.store.tabState.close(other.tab, answer: other.tab.isBusy ? .keepRunning : .stop)
        }
        activate(tab)
        let agentQuestion = askAgent && !busy.isEmpty ? CloseRequest(tabIDs: busy.map(\.id)) : nil
        if !running.isEmpty {
            delegate?.dialog = .closeTabs(TabCloseRequest(tabs: running, origin: .otherTabs, then: agentQuestion))
        } else if let agentQuestion {
            delegate?.dialog = .close(agentQuestion)
        }
    }

    /// Applies the answer of "Close the tab?": closes the tabs and stops their programs, or keeps
    /// them open; then asks about the busy tabs Close other tabs left for the close dialog.
    ///
    /// A tab whose agent started working while the question was open goes to the close dialog too:
    /// Close answered for its programs, not for the agent.
    ///
    /// - Parameters:
    ///   - close: True for Close, false for Cancel.
    ///   - dontAskAgain: From now on panes and tabs with programs close without asking.
    package func answerCloseTabs(close: Bool, dontAskAgain: Bool = false) {
        guard case .closeTabs(let request) = delegate?.dialog else { return }
        guard close else {
            delegate?.dialog = request.then.map { .close($0) }
            return
        }
        if dontAskAgain { app?.settingsApp.stopAskingBeforeClosingPane() }
        // Close other tabs asks about the tabs of every place of the strip.
        let tabs = request.tabs.compactMap { delegate?.stripTab(id: $0.tabID) }
        let askAgent = askBeforeClosingWorkingAgent
        var next = request.then
        let nowBusy = askAgent ? tabs.map(\.tab).filter(\.isBusy).map(\.id) : []
        if !nowBusy.isEmpty {
            var asked = next ?? CloseRequest(tabIDs: [])
            asked.tabIDs += nowBusy
            next = asked
        }
        // The next question first: closing the tabs below leaves it alone, as it does not name them.
        delegate?.dialog = next.map { .close($0) }
        for entry in tabs where !nowBusy.contains(entry.tab.id) {
            entry.store.tabState.close(entry.tab, answer: entry.tab.isBusy ? .keepRunning : .stop)
        }
    }

    /// Applies the answer of the close dialog.
    ///
    /// - Parameters:
    ///   - answer: Keep running, stop, or cancel.
    ///   - dontAskAgain: From now on busy tabs close without asking and keep running.
    package func answerClose(_ answer: CloseAnswer, dontAskAgain: Bool = false) {
        guard case .close(let request) = delegate?.dialog else { return }
        delegate?.dialog = nil
        guard answer != .cancel else { return }
        if dontAskAgain { app?.settingsApp.stopAskingBeforeClosingTab() }
        if let path = request.forgetting {
            if let copy = delegate?.workspace(at: path) { Task { await delegate?.forgetMissing(copy) } }
            return
        }
        for id in request.tabIDs {
            // Close other tabs asks about the busy tabs of every place of the strip.
            guard let entry = delegate?.stripTab(id: id) else { continue }
            if let paneID = request.paneID {
                // A pane gone meanwhile leaves the rest of its tab open: the question was about it alone.
                if let pane = entry.tab.panes[paneID] { entry.store.tabState.removePane(pane, from: entry.tab) }
            } else {
                entry.store.tabState.close(entry.tab, answer: answer)
            }
        }
    }

    /// Closes a tab: kept running in the background, or stopped with its processes.
    func close(_ tab: TabModel, answer: CloseAnswer, canReopen: Bool = true) {
        // A file's tab closes once its edits are on disk, as the editor decides.
        if tab.isFile, let files = delegate?.files, let document = files.document(id: tab.id) {
            files.closeTab(document)
            return
        }
        let workspace = workspace(of: tab)
        let busy = tab.isBusy
        if answer == .keepRunning, tab.content == .panes {
            // The neighbour is found in the strip, which the tab leaves next.
            if model.activeTabID == tab.id { activateNeighbor(of: tab) }
            tab.setOpen(false)
            app?.scheduleSave()
            return
        }
        if !workspace.isMain, let agent = tab.agentPane {
            workspace.lastAgent = agent.kind
            workspace.lastSessionID = agent.hasTranscript ? agent.sessionID : nil
            if busy && answer == .stop { workspace.markStopped(agent.kind) }
        }
        if canReopen, workspace.isMain || workspace.isWorkspace, let layout = tab.savedLayout {
            noteClosed(tab, of: workspace, layout: layout)
        }
        removeTab(tab)
    }

    /// Removes a tab and its panes; their terminals stop when the views let go of them.
    func removeTab(_ tab: TabModel) {
        // A file's tab gone another way, with its copy, takes its editor document along.
        if tab.isFile { delegate?.files?.forgetTab(id: tab.id) }
        let forgetting = dropFromCloseQuestions(tab)
        // Close other tabs of another place of the strip may ask about it there.
        for other in delegate?.otherPlaceTabs ?? [] { _ = other.dropFromCloseQuestions(tab) }
        app?.agentRunsApp.agentsStopped(tab.orderedPanes)
        for pane in tab.orderedPanes { delegate?.forgetDeferredDelete(of: pane.agentID) }
        if model.activeTabID == tab.id { activateNeighbor(of: tab) }
        model.tabs.removeAll { $0 === tab }
        forget(tab)
        if viewState.renaming == .tab(tab.id) || viewState.renaming == .tabRow(tab.id) { viewState.renaming = nil }
        delegate?.markSeen(tab)
        app?.noticesApp.forgetNotifications(of: tab)
        app?.scheduleSave()
        // Its last tab may have been all that kept a subagent's copy.
        let key = PathKey.normalized(tab.workspacePath)
        let freed = model.agentWorktrees.values.joined().filter { copy in
            PathKey.normalized(copy.path) == key && model.tabs(for: copy).isEmpty
        }
        agentCopies.scheduleSubagentCopyChecks(of: freed)
        // Nothing busy is left to ask about, which is when Forget does not ask at all. After the
        // removal: Forget closes the copy's other tabs.
        if let forgetting, let copy = delegate?.workspace(at: forgetting) {
            Task { await delegate?.forgetMissing(copy) }
        }
        app?.inbox.noteAgentStatusChanged()
    }

    /// Takes a removed tab out of the close question that names it.
    ///
    /// A question left about nothing goes: the window cannot draw it, and ⌘W would wait for its answer.
    ///
    /// - Returns: The copy of a Forget question that went this way; it is still to be forgotten.
    func dropFromCloseQuestions(_ tab: TabModel) -> URL? {
        switch delegate?.dialog {
        case .closePane(let request) where request.tabID == tab.id:
            delegate?.dialog = nil
        case .close(var request) where request.tabIDs.contains(tab.id):
            request.tabIDs.removeAll { $0 == tab.id }
            let left: ProjectDialog? = request.paneID == nil && !request.tabIDs.isEmpty ? .close(request) : nil
            delegate?.dialog = left
            if left == nil { return request.forgetting }
        case .closeTabs(var request)
        where request.tabs.contains { $0.tabID == tab.id } || request.then?.tabIDs.contains(tab.id) == true:
            request.tabs.removeAll { $0.tabID == tab.id }
            request.then?.tabIDs.removeAll { $0 == tab.id }
            if request.then?.tabIDs.isEmpty == true { request.then = nil }
            delegate?.dialog = request.tabs.isEmpty ? request.then.map { .close($0) } : .closeTabs(request)
        default:
            break
        }
        return nil
    }

    /// Drops a question about one pane: the pane closed, or left its tab for another one, where the
    /// question would look for it in vain.
    func dropQuestions(aboutPane paneID: UUID) {
        if case .closePane(let request) = delegate?.dialog, request.paneID == paneID { delegate?.dialog = nil }
        if case .close(let request) = delegate?.dialog, request.paneID == paneID { delegate?.dialog = nil }
    }

    func removePane(_ pane: PaneModel, from tab: TabModel) {
        // Its shell exited, or its agent, while a question about it was open: nothing is left to ask about.
        dropQuestions(aboutPane: pane.id)
        app?.agentRunsApp.agentsStopped([pane])
        delegate?.forgetDeferredDelete(of: pane.agentID)
        if !tab.remove(pane.id) {
            if !workspace(of: tab).isMain, pane.kind.isAgent {
                workspace(of: tab).lastSessionID = pane.hasTranscript ? pane.sessionID : nil
            }
            removeTab(tab)
        }
        app?.inbox.noteAgentStatusChanged()
        app?.scheduleSave()
    }

    private func activateNeighbor(of tab: TabModel) {
        let open = model.openTabs
        guard let index = open.firstIndex(where: { $0 === tab }) else {
            if model.activeTabID == tab.id {
                model.activeTabID = open.first?.id
                app?.visibilityChanged()
            }
            return
        }
        let next = index + 1 < open.count ? open[index + 1] : (index > 0 ? open[index - 1] : nil)
        model.activeTabID = next?.id
        app?.visibilityChanged()
    }

    /// Opens the most recently closed tab of the main checkout or a workspace again (⇧⌘T), back in its place in the
    /// strip (``ProjectTabs/reopenIndex(of:in:among:)``).
    package func reopenClosedTab() {
        guard let (closed, copy) = takeLastClosed() else { return }
        let layout = closed.layout
        let tab = TabModel(workspacePath: copy.path)
        var started: [(PaneModel, PaneState)] = []
        tab.tree = PaneTree.restore(layout.content) { state in
            let pane = PaneModel(kind: state.kind, directory: state.directory)
            pane.lastActivity = state.lastActivity
            pane.names.saved = state.sessionName
            tab.panes[pane.id] = pane
            started.append((pane, state))
            return pane.id
        }
        tab.focusedPaneID = tab.tree?.firstLeaf
        tab.rename(layout.title)
        model.tabs.insert(tab, at: ProjectTabs.reopenIndex(of: closed, in: model.tabs, among: model.tabs(for: copy)))
        noteReopened(closed, as: tab.id)
        for (pane, state) in started {
            programs.launch(pane, start: state.sessionID.map { .resume(sessionID: $0) })
        }
        if !copy.isMain, let agent = tab.agentPane {
            copy.lastAgent = agent.kind
            copy.markStopped(nil)
        }
        activate(tab)
    }
}

/// A program in front of a shell, as a close dialog names it.
private struct ShellProgram {
    /// Its command line; `nil` when it can't be read, or the shell itself runs a builtin, a loop or a function.
    var name: String?
}
