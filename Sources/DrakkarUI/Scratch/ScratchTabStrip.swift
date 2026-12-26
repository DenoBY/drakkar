import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

final class ScratchTabStrip {
    private let scratch: ScratchStore
    private let foregrounds: PaneForegrounds
    private let row: TabStripRow
    /// The machines of the tabs and of "+"; `nil` keeps Scratch on this Mac.
    var machine: ScratchMachineModel?

    private var keymap: [String: String] { scratch.keymap }

    init(row: TabStripRow, scratch: ScratchStore, foregrounds: PaneForegrounds) {
        self.row = row
        self.scratch = scratch
        self.foregrounds = foregrounds
        row.delegate = self
    }

    func render() {
        row.newButton.toolTip = Keymap.tip("New tab", command: "newTab", in: keymap)
        row.show(scratch.tabs.map(face), activeID: scratch.activeTab?.id)
    }

    private func face(of tab: ScratchTab) -> TabFace {
        let isAgent = tab.agent.isAgent
        var face = TabFace(id: tab.id, mark: isAgent ? .agent(tab.agent) : .shell, name: scratch.title(of: tab))
        face.note = mark(of: tab).map(TabFace.Note.init)
        face.status = isAgent ? tab.status : .idle
        face.dot = dot(of: tab)
        face.unseenRing = tab.unseenEvent?.dotStyle
        face.dotTip = tab.status.dotTip(word: tab.statusWord, unseen: tab.unseenEvent)
        if scratch.activeTab === tab { face.closeTip = Keymap.tip("Close tab", command: "closep", in: keymap) }
        if scratch.renaming == tab.id { face.renamePlaceholder = scratch.automaticTitle(of: tab) }
        return face
    }

    /// The dot of `tab`: its agent's status, idle until the agent reports in, grey while its server does not answer, red
    /// once its session there is lost; a shell has one only when it did not start.
    private func dot(of tab: ScratchTab) -> DotStyle {
        if let link = machine?.tabs[tab.id]?.link { return link.isQuiet ? .quiet : .error }
        if tab.isStarting, tab.status != .needsYou { return .idle }
        return tab.agent.isAgent || tab.status == .error ? tab.status.dotStyle : .hidden
    }

    private func mark(of tab: ScratchTab) -> TabMachineMark? {
        machine.flatMap { machine in
            machine.tabs[tab.id].flatMap { machine.machines.machine(named: $0.name) }.map(TabMachineMark.init)
        }
    }

    // MARK: - Opening

    /// Opens a tab on the machine of the last agent's tab: the buttons of a window without tabs, and the commands.
    func openTab(_ kind: ScratchTabKind) {
        scratch.newTab(kind, on: scratch.lastMachine)
    }

    /// Opens the menu of "+": the agents and Shell on this Mac, then on each server; ↵ opens the main agent on the machine of
    /// the tab in front.
    func showNewTabMenu() {
        let here = scratch.activeTab.flatMap { machine?.tabs[$0.id]?.name }
        guard let machine, machine.machines.hasServers else {
            let open = { [weak scratch] (kind: AgentKind) in
                _ = scratch?.newTab(running: kind, on: nil)
            }
            let section = NewTabSection(
                place: "",
                icon: .folder,
                isHere: true,
                agents: scratch.agentChoices,
                open: open
            )
            row.openNewTabMenu(NewTabMenu.entries([section], order: []))
            return
        }
        let thisMac = machine.machines.thisMac.name
        let sections = machine.machines.all.map { summary in
            NewTabSection(
                title: summary.name,
                place: summary.name == thisMac ? scratch.folderFromSettings.lastPathComponent : "scratch",
                icon: .folder,
                refusal: summary.health.isReachable ? nil : "\(summary.name) · \(summary.health.word)",
                isHere: summary.name == here ?? thisMac,
                agents: summary.name == thisMac
                    ? scratch.agentChoices : scratch.agentChoices(onServerNamed: summary.name)
            ) { [weak machine] kind in machine?.openTab(running: kind, on: summary.name) }
        }
        row.openNewTabMenu(NewTabMenu.entries(sections, order: machine.machines.all.map(\.name)))
    }

    private func showAllTabsMenu() {
        let rows: [MenuEntry] = scratch.tabs.map { tab in
            let pick = { [weak self, weak tab] in
                guard let self, let tab else { return }
                scratch.activate(tab)
                row.revealActive()
            }
            let isCurrent = scratch.activeTab === tab
            var item = TabStripView.allTabsRow(scratch.title(of: tab), isCurrent: isCurrent, pick: pick)
            item.glyph = tab.agent.mark
            item.iconColor = tab.agent.markColor
            if let mark = mark(of: tab) {
                item.titleCount = (mark.text, mark.color)
                item.hint = mark.tip
            }
            let dot = dot(of: tab)
            if dot != .hidden { item.titleDot = dot }
            return .item(item)
        }
        row.openAllTabsMenu([.header("TABS", trailing: ScratchStore.name)] + rows)
    }

    // MARK: - Closing

    func close(_ closing: [ScratchTab], origin: TabCloseRequest.Origin) {
        foregrounds.ask(about: closing.compactMap(\.pane)) { [weak scratch] foregrounds, _ in
            guard let scratch else { return }
            // A server's host answers a while later: a tab may have closed meanwhile.
            let open = closing.filter { tab in scratch.tabs.contains { $0 === tab } }
            scratch.requestClose(open, origin: origin, foregrounds: foregrounds)
        }
    }

    private func closeOthers(than tab: ScratchTab) {
        scratch.activate(tab)
        close(scratch.tabs.filter { $0 !== tab }, origin: .otherTabs)
    }

    // MARK: - The menu of a tab

    private func showMenu(of tab: ScratchTab, at point: NSPoint) {
        guard let window = row.window else { return }
        var rename = MenuItem("Rename tab…", icon: .pencil) { [weak scratch] in scratch?.beginRename(tab) }
        rename.iconColor = Theme.Color.textBody
        let key = scratch.activeTab === tab ? Keymap.keys(ofCommand: "closep", in: keymap) : nil
        let close = MenuItem("Close tab", icon: .close, key: key, hint: closeHint(of: tab)) { [weak self] in
            self?.close([tab], origin: .tab)
        }
        var others = MenuItem("Close other tabs", icon: .closeOthers) { [weak self] in self?.closeOthers(than: tab) }
        others.isEnabled = scratch.tabs.count > 1
        let menu = PopupMenu(
            [
                .header(
                    "TAB",
                    trailingGlyph: tab.agent.mark,
                    glyphColor: tab.agent.markColor,
                    trailing: scratch.title(of: tab)
                ),
                .item(rename), .divider, .item(close), .item(others),
            ],
            width: Metrics.tabMenuWidth
        )
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    private func closeHint(of tab: ScratchTab) -> String {
        let known = foregrounds.known(in: tab.pane.map { [$0] } ?? [])
        let programs =
            scratch.askBeforeClosingRunningPane ? scratch.runningPrograms(in: tab, foregrounds: known) : nil
        return RunningPrograms.askingHint(isAgentBusy: tab.isBusy, programs: programs) ?? "Closes without asking"
    }
}

extension ScratchTabStrip: TabStripRowDelegate {
    func tabStripRow(_ row: TabStripRow, perform action: TabStripAction) {
        switch action {
        case .newTab: showNewTabMenu()
        case .allTabs: showAllTabsMenu()
        case .tab(let id, let action):
            guard let tab = scratch.tab(id: id) else { return }
            perform(action, on: tab)
        }
    }

    private func perform(_ action: TabAction, on tab: ScratchTab) {
        switch action {
        case .activate: scratch.activate(tab)
        case .keep: break
        case .close: close([tab], origin: .tab)
        case .showMenu(let point): showMenu(of: tab, at: point)
        case .rename(let name): scratch.rename(tab, to: name)
        case .cancelRename: scratch.cancelRename()
        case .move(let index):
            scratch.move(tab, to: index)
            // The row takes the new order before the dropped tab lands.
            render()
        }
    }
}
