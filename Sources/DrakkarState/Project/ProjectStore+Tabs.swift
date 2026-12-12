import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectStore {
    // MARK: - Opening tabs

    /// Opens a shell or agent tab in the main checkout (the "+" menu, ⌘T).
    @discardableResult
    package func newTab(_ kind: AgentKind) -> TabModel {
        addTab(in: main.path, kind: kind, start: kind.isAgent ? .new(sessionID: UUID()) : nil)
    }

    /// Switches to a tab; a tab running in the background comes back to the strip.
    package func activate(_ tab: TabModel) {
        guard tabs.contains(where: { $0 === tab }) else { return }
        if !tab.isOpen { tab.setOpen(true) }
        activeTabID = tab.id
        if tab.content == .panes { lastTabIDs[tab.workspacePath] = tab.id }
        mode = .workspaces
        app?.visibilityChanged()
        app?.scheduleSave()
    }

    /// Opens the main checkout's last tab (Open tab in the row's menu), or a shell when there is none.
    ///
    /// A click on the row goes through ``clickRow(_:)``, which starts nothing by itself.
    package func openMain() {
        if let last = lastTabIDs[main.path].flatMap(tab(id:)) ?? mainTabs.last {
            activate(last)
        } else {
            newTab(.shell)
        }
    }

    /// Opens a workspace's tab: the running one, or its agent started again.
    ///
    /// For links, notices and Open tab; a click on the row goes through ``clickRow(_:)``.
    package func open(_ workspace: WorkspaceModel) {
        if workspace.isMain {
            openMain()
            return
        }
        if let tab = tab(for: workspace) {
            activate(tab)
            return
        }
        let agent = workspace.lastAgent ?? workspace.stoppedAgent ?? .defaultAgent
        workspace.markStopped(nil)
        guard agent.isAgent else {
            addTab(in: workspace.path, kind: .shell, start: nil)
            return
        }
        if let session = workspace.lastSessionID {
            addTab(in: workspace.path, kind: agent, start: .resume(sessionID: session))
            return
        }
        let tab = addTab(in: workspace.path, kind: agent, start: nil)
        Task { [weak self] in
            guard let self, let pane = tab.orderedPanes.first else { return }
            let start = await self.latestSession(in: workspace.path) ?? .new(sessionID: UUID())
            self.launch(pane, start: start)
        }
    }

    /// Opens a tab drawn by another part of the app, or switches to it when it is open.
    @discardableResult
    package func openCustomTab(_ content: CustomTabContent, in workspace: WorkspaceModel? = nil) -> TabModel {
        if let open = tabs.first(where: {
            if case .custom(let existing) = $0.content {
                return existing.kind == content.kind && existing.key == content.key
            }
            return false
        }) {
            activate(open)
            return open
        }
        let tab = TabModel(workspacePath: (workspace ?? main).path, content: .custom(content))
        tabs.append(tab)
        activate(tab)
        return tab
    }

    /// Puts the tab of a file opened in the editor into the strip, its id the document's: at the end, or right after
    /// the tab `after` when it is open.
    func addFileTab(id: UUID, copy: URL, title: String, after: UUID? = nil) {
        guard tab(id: id) == nil else { return }
        let content = CustomTabContent(kind: CustomTabContent.fileKind, key: id.uuidString, title: title)
        let tab = TabModel(id: id, workspacePath: copy, content: .custom(content))
        if let after, let index = tabs.firstIndex(where: { $0.id == after }) {
            tabs.insert(tab, at: index + 1)
        } else {
            tabs.append(tab)
        }
    }

    /// Takes the tab of a file the editor closed out of the strip.
    func removeFileTab(id: UUID) {
        if let tab = tab(id: id), tab.isFile { removeTab(tab) }
    }

    @discardableResult
    func addTab(in path: URL, kind: AgentKind, start: AgentStart?, activating: Bool = true) -> TabModel {
        let tab = TabModel(workspacePath: path)
        let pane = PaneModel(kind: kind, directory: path)
        tab.add(pane, beside: nil, axis: .sideBySide)
        tabs.append(tab)
        if kind.isAgent { pane.isStarting = true }
        if kind == .shell || start != nil { launch(pane, start: start) }
        if let workspace = workspace(at: path), !workspace.isMain {
            workspace.lastAgent = kind
            workspace.markStopped(nil)
        }
        if activating {
            activate(tab)
        } else {
            // In the strip, running, but the user stays where he is.
            app?.scheduleSave()
        }
        return tab
    }

    /// Starts the program of a pane: a shell at once, an agent through the app's launchers.
    func launch(_ pane: PaneModel, start: AgentStart?) {
        pane.prepareForStart()
        if !pane.kind.isAgent {
            pane.isStarting = false
            pane.status = .idle
            let shell = app?.settings.shell
            let tab = tab(of: pane)
            let integration =
                services.shellIntegration?.environment(
                    paneID: pane.agentID,
                    shell: shell,
                    inherited: services.environment,
                    additionalDirectories: tab.map(additionalDirectories(of:)) ?? [],
                    flowPlugins: app?.flows.pluginFolder(forProject: project.root)
                ) ?? [:]
            let workspace = tab.map(workspaceEnvironment(of:)) ?? [:]
            let environment = integration.merging(workspace) { _, own in own }
            if isServerPlace {
                openServerShell(in: pane, environment: environment)
            } else {
                pane.command = PaneCommand(command: shell, directory: pane.directory, environment: environment)
                pane.generation += 1
            }
        } else if isServerPlace {
            // The server's host launches it with its own program and files.
            app?.launchServerAgent(in: pane, start: start, of: self)
        } else {
            app?.launchAgent(in: pane, start: start)
        }
        app?.inbox.noteAgentStatusChanged()
        app?.scheduleSave()
    }

    /// The newest session in `directory` that runs nowhere, to continue it.
    func latestSession(in directory: URL) async -> AgentStart? {
        let sessions = await services.sessions.sessions(in: [directory])
        let live = await services.sessions.liveSessions()
        let open = Set(tabs.flatMap(\.orderedPanes).compactMap(\.sessionID))
        return AgentStart.latestResumable(
            in: directory,
            sessions: sessions,
            live: live,
            open: open,
            asked: askStore?.sessionIDs ?? []
        )
    }

    // MARK: - Splits

    /// Adds a shell or agent pane next to the focused pane of the active tab, in the same copy.
    @discardableResult
    package func split(_ axis: SplitAxis, kind: AgentKind, in tab: TabModel? = nil) -> PaneModel? {
        // A retired tab's folder is gone: nothing new runs there.
        guard let tab = tab ?? activeTab, tab.content == .panes, tab.retirement == nil else { return nil }
        let pane = PaneModel(kind: kind, directory: tab.workspacePath)
        tab.add(pane, beside: tab.focusedPane?.id, axis: axis)
        launch(pane, start: kind.isAgent ? .new(sessionID: UUID()) : nil)
        return pane
    }

    /// Opens a shell for a command the user runs himself, as Install in terminal does: the
    /// Workspaces mode, the active tab split right with the shell in its folder, or a new shell tab
    /// when no tab holds panes.
    ///
    /// - Returns: The new shell pane.
    package func openShellOnTheRight() -> PaneModel? {
        if let tab = activeTab, tab.content == .panes, tab.retirement == nil {
            let pane = PaneModel(kind: .shell, directory: tab.workspacePath)
            tab.addRight(pane)
            launch(pane, start: nil)
            activate(tab)
            return pane
        }
        return newTab(.shell).orderedPanes.first
    }

    // MARK: - Closing

    /// Closes the focused pane (⌘W); the last pane closes its tab.
    ///
    /// A working agent asks with the close dialog; a shell pane with a program in front of the
    /// shell asks "Close the pane?". While a question is open, ⌘W does nothing: the key that raised
    /// it does not answer it.
    ///
    /// - Parameter foreground: What runs in the focused pane's terminal.
    package func requestCloseFocusedPane(_ foreground: PaneForeground) {
        guard dialog == nil, let tab = activeTab else { return }
        // A retired tab goes whole, as its strip's Close tab does: nothing in it runs.
        guard let pane = tab.focusedPane, tab.retirement == nil else {
            requestClose(tab)
            return
        }
        let isAlone = tab.orderedPanes.count == 1
        if pane.kind.isAgent, pane.displayStatus.isBusy {
            if isAlone {
                requestClose(tab)
            } else if askBeforeClosingWorkingAgent {
                dialog = .close(CloseRequest(tabIDs: [tab.id], paneID: pane.id))
            } else {
                removePane(pane, from: tab)
            }
            return
        }
        let isShell = pane.kind == .shell || pane.isInShell
        if isShell, askBeforeClosingRunningPane, let program = runningProgram(foreground) {
            dialog = .closePane(PaneCloseRequest(tabID: tab.id, paneID: pane.id, program: program.name))
            return
        }
        if isAlone { requestClose(tab) } else { removePane(pane, from: tab) }
    }

    /// The command line "Close the pane?" names; `nil` for the generic sentence: the pid is
    /// unknown, unreadable, or the shell itself runs a builtin, a loop or a function.
    private func programName(_ pid: Int32?) -> String? {
        guard let pid, !services.commandLines.isSessionShell(pid) else { return nil }
        return services.commandLines.arguments(of: pid).flatMap { ProcessArguments.commandLine($0) }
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
        guard case .closePane(let request) = dialog else { return }
        dialog = nil
        guard close else { return }
        if dontAskAgain { app?.stopAskingBeforeClosingPane() }
        guard let tab = tab(id: request.tabID), let pane = tab.panes[request.paneID] else { return }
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
                dialog = .close(CloseRequest(tabIDs: [tab.id]))
            } else {
                close(tab, answer: .keepRunning)
            }
            return
        }
        if askBeforeClosingRunningPane, let programs = runningPrograms(in: tab, foregrounds: foregrounds) {
            dialog = .closeTabs(TabCloseRequest(tabs: [programs], origin: .tab, then: nil))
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
    /// The questions are this store's, the place on show.
    ///
    /// - Parameters:
    ///   - tab: The tab that stays.
    ///   - foregrounds: What runs in the terminals of the panes, by pane id.
    package func closeOtherTabs(than tab: TabModel, foregrounds: [UUID: PaneForeground] = [:]) {
        let others = strip.tabs.filter { $0.tab !== tab }
        let askAgent = askBeforeClosingWorkingAgent
        let busy = others.map(\.tab).filter(\.isBusy)
        let running =
            askBeforeClosingRunningPane
            ? others.filter { !$0.tab.isBusy }.compactMap {
                $0.store.runningPrograms(in: $0.tab, foregrounds: foregrounds)
            }
            : []
        let asked = Set(running.map(\.tabID))
        for other in others where (!other.tab.isBusy || !askAgent) && !asked.contains(other.tab.id) {
            other.store.close(other.tab, answer: other.tab.isBusy ? .keepRunning : .stop)
        }
        activate(tab)
        let agentQuestion = askAgent && !busy.isEmpty ? CloseRequest(tabIDs: busy.map(\.id)) : nil
        if !running.isEmpty {
            dialog = .closeTabs(TabCloseRequest(tabs: running, origin: .otherTabs, then: agentQuestion))
        } else if let agentQuestion {
            dialog = .close(agentQuestion)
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
        guard case .closeTabs(let request) = dialog else { return }
        guard close else {
            dialog = request.then.map { .close($0) }
            return
        }
        if dontAskAgain { app?.stopAskingBeforeClosingPane() }
        // Close other tabs asks about the tabs of every place of the strip.
        let tabs = request.tabs.compactMap { stripTab(id: $0.tabID) }
        let askAgent = askBeforeClosingWorkingAgent
        var next = request.then
        let nowBusy = askAgent ? tabs.map(\.tab).filter(\.isBusy).map(\.id) : []
        if !nowBusy.isEmpty {
            var asked = next ?? CloseRequest(tabIDs: [])
            asked.tabIDs += nowBusy
            next = asked
        }
        // The next question first: closing the tabs below leaves it alone, as it does not name them.
        dialog = next.map { .close($0) }
        for entry in tabs where !nowBusy.contains(entry.tab.id) {
            entry.store.close(entry.tab, answer: entry.tab.isBusy ? .keepRunning : .stop)
        }
    }

    /// Applies the answer of the close dialog.
    ///
    /// - Parameters:
    ///   - answer: Keep running, stop, or cancel.
    ///   - dontAskAgain: From now on busy tabs close without asking and keep running.
    package func answerClose(_ answer: CloseAnswer, dontAskAgain: Bool = false) {
        guard case .close(let request) = dialog else { return }
        dialog = nil
        guard answer != .cancel else { return }
        if dontAskAgain { app?.stopAskingBeforeClosingTab() }
        if let path = request.forgetting {
            if let copy = workspace(at: path) { Task { await forgetMissing(copy) } }
            return
        }
        for id in request.tabIDs {
            // Close other tabs asks about the busy tabs of every place of the strip.
            guard let entry = stripTab(id: id) else { continue }
            if let paneID = request.paneID {
                // A pane gone meanwhile leaves the rest of its tab open: the question was about it alone.
                if let pane = entry.tab.panes[paneID] { entry.store.removePane(pane, from: entry.tab) }
            } else {
                entry.store.close(entry.tab, answer: answer)
            }
        }
    }

    /// Closes a tab: kept running in the background, or stopped with its processes.
    func close(_ tab: TabModel, answer: CloseAnswer) {
        // A file's tab closes once its edits are on disk, as the editor decides.
        if tab.isFile, let files, let document = files.document(id: tab.id) {
            files.closeTab(document)
            return
        }
        let workspace = workspace(of: tab)
        let busy = tab.isBusy
        if answer == .keepRunning, tab.content == .panes {
            // The neighbour is found in the strip, which the tab leaves next.
            if activeTabID == tab.id { activateNeighbor(of: tab) }
            tab.setOpen(false)
            app?.scheduleSave()
            return
        }
        if !workspace.isMain, let agent = tab.agentPane {
            workspace.lastAgent = agent.kind
            workspace.lastSessionID = agent.hasTranscript ? agent.sessionID : nil
            if busy && answer == .stop { workspace.markStopped(agent.kind) }
        } else if workspace.isMain, let layout = tab.savedLayout {
            closedMainTabs.append(closedTab(tab, layout: layout))
        }
        removeTab(tab)
    }

    /// Removes a tab and its panes; their terminals stop when the views let go of them.
    func removeTab(_ tab: TabModel) {
        // A file's tab gone another way, with its copy, takes its editor document along.
        if tab.isFile { files?.forgetTab(id: tab.id) }
        let forgetting = dropFromCloseQuestions(tab)
        // Close other tabs of another place of the strip may ask about it there.
        for store in placeGroup where store !== self { _ = store.dropFromCloseQuestions(tab) }
        app?.agentsStopped(tab.orderedPanes)
        for pane in tab.orderedPanes { review?.forgetDeferredDelete(of: pane.agentID) }
        if activeTabID == tab.id { activateNeighbor(of: tab) }
        tabs.removeAll { $0 === tab }
        if lastTabIDs[tab.workspacePath] == tab.id { lastTabIDs[tab.workspacePath] = nil }
        if renaming == .tab(tab.id) || renaming == .tabRow(tab.id) { renaming = nil }
        markSeen(tab)
        app?.forgetNotifications(of: tab)
        app?.scheduleSave()
        // Its last tab may have been all that kept a subagent's copy.
        let key = PathKey.normalized(tab.workspacePath)
        let freed = agentWorktrees.values.joined().filter { copy in
            PathKey.normalized(copy.path) == key && tabs(for: copy).isEmpty
        }
        scheduleSubagentCopyChecks(of: freed)
        // Nothing busy is left to ask about, which is when Forget does not ask at all. After the
        // removal: Forget closes the copy's other tabs.
        if let forgetting, let copy = workspace(at: forgetting) { Task { await forgetMissing(copy) } }
        app?.inbox.noteAgentStatusChanged()
    }

    /// Takes a removed tab out of the close question that names it.
    ///
    /// A question left about nothing goes: the window cannot draw it, and ⌘W would wait for its answer.
    ///
    /// - Returns: The copy of a Forget question that went this way; it is still to be forgotten.
    private func dropFromCloseQuestions(_ tab: TabModel) -> URL? {
        switch dialog {
        case .closePane(let request) where request.tabID == tab.id:
            dialog = nil
        case .close(var request) where request.tabIDs.contains(tab.id):
            request.tabIDs.removeAll { $0 == tab.id }
            dialog = request.paneID == nil && !request.tabIDs.isEmpty ? .close(request) : nil
            if dialog == nil { return request.forgetting }
        case .closeTabs(var request)
        where request.tabs.contains { $0.tabID == tab.id } || request.then?.tabIDs.contains(tab.id) == true:
            request.tabs.removeAll { $0.tabID == tab.id }
            request.then?.tabIDs.removeAll { $0 == tab.id }
            if request.then?.tabIDs.isEmpty == true { request.then = nil }
            dialog = request.tabs.isEmpty ? request.then.map { .close($0) } : .closeTabs(request)
        default:
            break
        }
        return nil
    }

    /// Drops a question about one pane: the pane closed, or left its tab for another one, where the
    /// question would look for it in vain.
    func dropQuestions(aboutPane paneID: UUID) {
        if case .closePane(let request) = dialog, request.paneID == paneID { dialog = nil }
        if case .close(let request) = dialog, request.paneID == paneID { dialog = nil }
    }

    func removePane(_ pane: PaneModel, from tab: TabModel) {
        // Its shell exited, or its agent, while a question about it was open: nothing is left to ask about.
        dropQuestions(aboutPane: pane.id)
        app?.agentsStopped([pane])
        review?.forgetDeferredDelete(of: pane.agentID)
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
        let open = openTabs
        guard let index = open.firstIndex(where: { $0 === tab }) else {
            if activeTabID == tab.id {
                activeTabID = open.first?.id
                app?.visibilityChanged()
            }
            return
        }
        let next = index + 1 < open.count ? open[index + 1] : (index > 0 ? open[index - 1] : nil)
        activeTabID = next?.id
        app?.visibilityChanged()
    }

    /// Opens the most recently closed tab of the main checkout again (⇧⌘T), back in its place in the
    /// strip (``reopenIndex(of:)``).
    package func reopenClosedTab() {
        guard let closed = closedMainTabs.popLast() else { return }
        let layout = closed.layout
        let tab = TabModel(workspacePath: main.path)
        var started: [(PaneModel, PaneState)] = []
        tab.tree = PaneTree.restore(layout.content) { state in
            let pane = PaneModel(kind: state.kind, directory: state.directory)
            pane.lastActivity = state.lastActivity
            pane.savedName = state.sessionName
            tab.panes[pane.id] = pane
            started.append((pane, state))
            return pane.id
        }
        tab.focusedPaneID = tab.tree?.firstLeaf
        tab.rename(layout.title)
        tabs.insert(tab, at: reopenIndex(of: closed))
        // The tab is back under a new id, so a notice of the closed one cannot open it: the tabs closed
        // after it find it as their neighbour by the new one.
        for index in closedMainTabs.indices {
            if closedMainTabs[index].left == closed.id { closedMainTabs[index].left = tab.id }
            if closedMainTabs[index].right == closed.id { closedMainTabs[index].right = tab.id }
        }
        for (pane, state) in started {
            launch(pane, start: state.sessionID.map { .resume(sessionID: $0) })
        }
        activate(tab)
    }

    /// The layout of a main checkout's tab that is closing, with its place among the copy's tabs.
    private func closedTab(_ tab: TabModel, layout: TabLayout) -> ClosedTab {
        let own = mainTabs
        let index = own.firstIndex { $0 === tab } ?? own.count
        return ClosedTab(
            id: tab.id,
            layout: layout,
            left: index > 0 ? own[index - 1].id : nil,
            right: index + 1 < own.count ? own[index + 1].id : nil,
            index: index
        )
    }

    /// Where in ``tabs`` a closed tab of the main checkout goes back.
    ///
    /// After the tab that was on its left; that one gone, before the one that was on its right; both gone,
    /// at its old index among the main tabs, clamped to how many there are now. The neighbours come
    /// first: tabs opened, closed or moved elsewhere since shift an index, not the tab next to it.
    private func reopenIndex(of closed: ClosedTab) -> Int {
        let own = mainTabs
        func position(of id: UUID?) -> Int? {
            guard let id, let tab = own.first(where: { $0.id == id }) else { return nil }
            return tabs.firstIndex { $0 === tab }
        }
        if let left = position(of: closed.left) { return left + 1 }
        if let right = position(of: closed.right) { return right }
        if closed.index < own.count, let at = tabs.firstIndex(where: { $0 === own[closed.index] }) { return at }
        if let last = own.last, let at = tabs.firstIndex(where: { $0 === last }) { return at + 1 }
        return tabs.endIndex
    }

    // MARK: - Focus

    /// The tab a pane belongs to, open or in the background.
    package func tab(of pane: PaneModel) -> TabModel? {
        tabs.first { $0.panes[pane.id] === pane }
    }

    /// Records that a pane got keyboard focus: its tab's focused pane, and the order of focus that
    /// Review follows to send notes to the agent of your branch used last.
    package func paneFocused(_ pane: PaneModel) {
        guard let tab = tab(of: pane) else { return }
        tab.focusedPaneID = pane.id
        focusCount += 1
        pane.focusOrder = focusCount
    }

    // MARK: - Agents in panes

    /// The agent ended; its last screen stays with Restart and Open shell here under it.
    package func paneExited(_ pane: PaneModel, code: Int32) {
        // A retired agent typed in a shell stays the agent its strip names.
        if pane.isInShell, pane.retirement == nil {
            commandFinished(in: pane)
            return
        }
        // The meter of an agent that is gone would only mislead.
        pane.usage = nil
        guard pane.kind.isAgent, pane.command != nil, pane.exit == nil else { return }
        guard isServerPlace, let terminals = services.serverTerminals else {
            noteExit(of: pane, code: code)
            return
        }
        // A server's session may have ended with its machine: the pane tells Lost rather than an exit, and one
        // notice tells the restart for all its panes.
        let (generation, id) = (pane.generation, pane.id)
        Task { [weak self, weak pane] in
            let ended = await terminals.endedWithMachine(pane: id)
            // Re-check after await: the pane may have closed or started again meanwhile.
            guard let self, let pane, pane.generation == generation, pane.exit == nil else { return }
            pane.endedWithMachine = ended
            if let ended { self.app?.sessionEndedWithMachine(pane, of: self, at: ended) }
            self.noteExit(of: pane, code: code)
        }
    }

    private func noteExit(of pane: PaneModel, code: Int32) {
        app?.endSubagentSessions(of: [pane])
        let before = pane.displayStatus
        // A session that ended with its machine is no exit of its agent: the host that started anew knows nothing of
        // it, and the restart's one notice tells it, not a notice of each agent.
        if let app, pane.endedWithMachine == nil {
            app.agentExited(pane, code: code)
        } else {
            pane.noteExit(code: code)
        }
        if let tab = tab(of: pane) { app?.statusChanged(of: pane, in: tab, of: self, from: before) }
        app?.scheduleSave()
    }

    /// The pane's terminal could not be created: the strip under it offers Retry, with the time of
    /// this attempt.
    package func paneDidNotStart(_ pane: PaneModel, at date: Date = Date(), onServer failure: ServerStartFailure? = nil)
    {
        pane.startFailure = date
        pane.serverStartFailure = failure
        app?.inbox.noteAgentStatusChanged()
    }

    /// The pane's terminal is up, at once or after Retry.
    package func paneStarted(_ pane: PaneModel) {
        // Every new terminal reports here, from inside layout; a write would wake the pane's view for nothing.
        if pane.startFailure != nil { pane.startFailure = nil }
    }

    /// The terminal asks to close the pane: a shell exited, or a key was pressed after the agent exited.
    package func paneRequestedClose(_ pane: PaneModel) {
        guard let tab = tabs.first(where: { $0.panes[pane.id] === pane }) else { return }
        if pane.retirement != nil {
            // ↵ under a retired agent's strip means Resume, as the strip says. The shell a retired agent
            // was typed in exits too: its strip stays until Resume or Close tab.
            if pane.kind.isAgent, !pane.isInShell, pane.exit != nil { Task { await resumeRetired(pane) } }
            return
        }
        if pane.kind.isAgent, !pane.isInShell {
            // ↵ under the exit strip means Restart, as the strip says.
            if pane.exit != nil { restart(pane) }
            return
        }
        removePane(pane, from: tab)
    }

    /// A command in the pane's shell finished: an agent typed there is gone even if it never said
    /// goodbye (killed, crashed), so the pane is a shell again; any other command that ran long is told
    /// (``AppStore/commandFinished(in:of:exitCode:duration:)``).
    ///
    /// - Parameters:
    ///   - pane: The pane whose shell told the end.
    ///   - exitCode: The command's exit status; `nil` when the shell did not tell it.
    ///   - duration: How long the command ran; `nil` when it is not known, as for an agent that exited.
    package func commandFinished(in pane: PaneModel, exitCode: Int? = nil, duration: Duration? = nil) {
        pane.commandEnded()
        guard pane.isInShell else {
            if let duration { app?.commandFinished(in: pane, of: self, exitCode: exitCode, duration: duration) }
            return
        }
        guard pane.retirement == nil else { return }
        app?.endSubagentSessions(of: [pane])
        pane.leaveShell()
        app?.tellTurn(.shellLeft, of: pane)
        app?.scheduleSave()
    }

    /// Starts the agent again in the pane, the default one in a shell: the start that could not run, the same session when it has
    /// one, a new one otherwise.
    package func restart(_ pane: PaneModel) {
        // Its folder is gone: nothing can run there.
        guard pane.retirement == nil else { return }
        if !pane.kind.isAgent { pane.kind = .defaultAgent }
        let start: AgentStart =
            if let unlaunched = pane.unlaunchedStart {
                unlaunched
            } else if pane.hasTranscript, let session = pane.sessionID {
                .resume(sessionID: session)
            } else {
                .new(sessionID: UUID())
            }
        launch(pane, start: start)
    }

    /// Replaces the exited agent with a shell in the same folder.
    package func openShell(in pane: PaneModel) {
        guard pane.retirement == nil else { return }
        pane.kind = .shell
        launch(pane, start: nil)
    }

    // MARK: - Rename

    /// Turns a name into a field in place.
    package func beginRename(_ target: RenameTarget) {
        renaming = target
    }

    /// Closes the rename field without changing the name.
    package func cancelRename() {
        renaming = nil
    }

    /// Renames a workspace in the list and on its tab; the branch and folder keep their names.
    package func rename(_ workspace: WorkspaceModel, to name: String) {
        renaming = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !workspace.isMain else { return }
        workspace.rename(trimmed == workspace.folderName ? nil : trimmed)
        let key = PathKey.normalized(workspace.path)
        updatePreferences { $0.workspaceNames[key] = workspace.displayName }
    }

    /// Remembers where the user dragged a tab's dividers, so the splits keep their sizes after a restart.
    ///
    /// - Parameters:
    ///   - ratios: Share of each split's first half, in ``PaneTree/ratios`` order.
    ///   - tab: The tab whose splits were resized.
    package func setSplitRatios(_ ratios: [Double], in tab: TabModel) {
        guard let tree = tab.tree else { return }
        let resized = tree.withRatios(ratios)
        guard resized != tree else { return }
        tab.tree = resized
        app?.scheduleSave()
    }

    /// Renames only the tab's title; the workspace and the agent's session keep their names.
    ///
    /// An empty title gives the tab back its automatic one.
    package func rename(_ tab: TabModel, to title: String) {
        renaming = nil
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        tab.rename(trimmed.isEmpty ? nil : trimmed)
        app?.scheduleSave()
    }

    // MARK: - Order

    /// The strip positions a tab can be dragged to: those of the tabs in its group.
    ///
    /// The strip groups the main checkout's tabs, then each workspace's in sidebar order, then the
    /// rest (``orderedTabs``), and the saved layout keeps the order only within a copy, so a tab
    /// moves among its own group. `nil` when the tab is not in the strip.
    package func stripSpan(of tab: TabModel) -> ClosedRange<Int>? {
        let open = openTabs
        guard open.contains(where: { $0 === tab }) else { return nil }
        let group = stripGroup(of: tab)
        let members = open.indices.filter { stripGroup(of: open[$0]) == group }
        guard let first = members.first, let last = members.last else { return nil }
        return first...last
    }

    /// Moves a tab to `index` of ``openTabs``, kept within its group (``stripSpan(of:)``).
    ///
    /// Tabs in the background keep their place among the others; the order is saved with the layout.
    package func moveTab(_ tab: TabModel, to index: Int) {
        let open = openTabs
        guard let from = open.firstIndex(where: { $0 === tab }), let span = stripSpan(of: tab) else { return }
        let target = min(max(index, span.lowerBound), span.upperBound)
        guard target != from else { return }
        let neighbor = open[target]
        var reordered = tabs
        reordered.removeAll { $0 === tab }
        guard let at = reordered.firstIndex(where: { $0 === neighbor }) else { return }
        reordered.insert(tab, at: target > from ? at + 1 : at)
        tabs = reordered
        app?.scheduleSave()
    }

    /// The copy whose terminal tabs `tab` is grouped with in the strip; `nil` for the group at the
    /// end (custom tabs, agents' and external copies).
    private func stripGroup(of tab: TabModel) -> URL? {
        guard tab.content == .panes else { return nil }
        let path = tab.workspacePath
        return path == main.path || workspaces.contains(where: { $0.path == path }) ? path : nil
    }
}

/// A closed tab of the main checkout that ⇧⌘T can open again, and where it stood among the copy's tabs,
/// open or in the background.
struct ClosedTab {
    /// The id the tab had; the tabs closed before it may name it as their neighbour.
    var id: UUID
    var layout: TabLayout
    /// The ids of the tabs on either side of it when it closed.
    var left: UUID?
    var right: UUID?
    /// Its index among ``ProjectStore/mainTabs`` when it closed.
    var index: Int
}

/// A program in front of a shell, as a close dialog names it.
private struct ShellProgram {
    /// Its command line; `nil` when it can't be read, or the shell itself runs a builtin, a loop or a function.
    var name: String?
}
