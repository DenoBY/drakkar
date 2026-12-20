import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Turns a notice of the center into what it shows, and runs its links.
///
/// The center keeps values only; the presenter of a window knows the stores and the parts of the app its
/// links call, such as Settings › Flows or the output of a failed teardown. Undo, Retry and the links that
/// change something work while ``NoticeCenter/actionsLive(_:)`` says so; a link that leads somewhere works
/// while there is somewhere to go, whatever happened to the rest.
@MainActor
package final class NoticePresenter {
    let store: AppStore
    weak var hooks: WindowHooks?
    /// The window whose dialogs a link opens, such as the output of a teardown.
    weak var window: NSWindow?
    /// Opens Workspace settings of a project: over its window, which comes forward.
    package var openWorkspaceSettings: ((ProjectStore) -> Void)?
    /// Opens Workspace settings of a project with the question of which version of a shared line every machine keeps.
    package var chooseSharedVersion: ((ProjectStore, String) -> Void)?

    /// Creates the presenter of a window.
    ///
    /// - Parameters:
    ///   - store: The app state.
    ///   - hooks: The parts of the app links call; `nil` for a window without them, such as Settings.
    ///   - window: The window that shows the notices.
    package init(store: AppStore, hooks: WindowHooks?, window: NSWindow?) {
        self.store = store
        self.hooks = hooks
        self.window = window
    }

    var center: NoticeCenter { store.noticeCenter }

    /// Returns what `notice` shows: in a window's stack, or as a row of the history.
    package func face(of notice: Notice, inHistory: Bool = false) -> NoticeFace {
        var face = content(of: notice, inHistory: inHistory)
        face.count = notice.count
        if face.project == nil { face.project = notice.source.projectName }
        if face.tab == nil { face.tab = notice.source.tabTitle }
        if face.machine == nil { face.machine = machine(of: notice) }
        if let text = face.text {
            let lines = text.count { $0 == "\n" } + 1
            face.textLines = max(face.textLines, lines)
        }
        return face
    }

    /// Returns what an unsolved problem shows on top of the history, with the link that solves it.
    package func face(of problem: NoticeProblem) -> NoticeFace {
        switch problem {
        case .hookServerLost(let agent):
            var face = NoticeFace(
                mark: .dot(.error),
                title: Self.lostTitle(agent),
                text: "Statuses and flow checks pause."
            )
            face.tab = "Hook server"
            face.links = [.link(restartListening(closes: false))]
            return face
        case .teardownFailed(let entry):
            let notice = TeardownNotice(entry: entry, kind: .failed)
            var face = NoticeFace(mark: .dot(.error), title: notice.title, text: notice.detail)
            face.project =
                store.appWindows.project(at: notice.project)?.project.name ?? notice.project.lastPathComponent
            face.links = teardownLinks(entry, of: nil).map { .link($0) }
            return face
        case .sharedFilesConflict(let conflict):
            var face = NoticeFace(mark: .dot(.waiting), title: conflict.title, text: conflict.detail)
            face.project = conflict.projectName
            face.links = [.link(chooseLink(conflict, of: nil))]
            return face
        case .connectionSignInExpired(let key):
            let words = key.expiryWords(users: store.connections.signIns.users(of: key))
            var face = NoticeFace(mark: .dot(.error), title: words.title, text: words.detail)
            face.tab = key.machine.name
            face.links = [
                .link(
                    NoticeAction("Sign in…", role: .open) { [store] in
                        store.connections.signIns.signIn(key.connection, on: key.machine)
                    }
                )
            ]
            return face
        }
    }

    /// `docs/ changed on this Mac and HardBox` with Choose…, which asks which version every machine keeps over the
    /// project's Workspace settings, as Choose beside the line there does.
    func sharedFilesFace(_ conflict: SharedFilesConflict, of notice: Notice, inHistory: Bool) -> NoticeFace {
        var face = NoticeFace(mark: .dot(.waiting), title: conflict.title, text: conflict.detail)
        face.links = links([chooseLink(conflict, of: notice)], of: notice, inHistory)
        if face.project == nil, notice.source.projectName == nil { face.project = conflict.projectName }
        return face
    }

    /// Choose…: the question of which version every machine keeps, over Workspace settings of the conflict's project;
    /// the notice stays until the user chose.
    private func chooseLink(_ conflict: SharedFilesConflict, of notice: Notice?) -> NoticeAction {
        NoticeAction("Choose…", role: .open) { [weak self, center] in
            if let notice { center.acted(on: notice.id, closes: false) }
            guard let self, let project = store.appWindows.project(at: conflict.project) else { return }
            chooseSharedVersion?(project, conflict.line)
        }
    }

    // MARK: - Content

    // swiftlint:disable:next cyclomatic_complexity
    private func content(of notice: Notice, inHistory: Bool) -> NoticeFace {
        switch notice.content {
        case .agent(let state): return agentFace(state, of: notice, inHistory: inHistory)
        case .backlog(let changes): return backlogFace(changes, of: notice, inHistory: inHistory)
        case .flow(let changes): return flowFace(changes, of: notice, inHistory: inHistory)
        case .workspace(let shown): return workspaceFace(shown, of: notice, inHistory: inHistory)
        case .teardown(let shown): return teardownFace(shown, of: notice, inHistory: inHistory)
        case .hookServer(let kind): return hookFace(kind, of: notice, inHistory: inHistory)
        case .languageServer(let server): return serverFace(server, of: notice, inHistory: inHistory)
        case .burst(let burst): return burstFace(burst, of: notice, inHistory: inHistory)
        case .machine(let news): return machineFace(news, of: notice, inHistory: inHistory)
        case .excludedFolders(let change): return excludedFoldersFace(change, of: notice, inHistory: inHistory)
        default:
            return outcomeFace(of: notice, inHistory: inHistory) ?? commandFace(of: notice, inHistory: inHistory)
                ?? appFace(of: notice, inHistory: inHistory)
        }
    }

    /// Undo puts the tasks back last deleted first: each index holds with the ones deleted before it gone.
    private func deletedTasksFace(_ items: [BacklogNotice.Item], of notice: Notice, inHistory: Bool) -> NoticeFace {
        let words = notice.content.bannerWords
        var face = NoticeFace(mark: .dot(.done), title: words.title, text: words.detail)
        let root = notice.source.project
        let undo = action("Undo", .undo, of: notice, undone: true) { [store] in
            guard let root else { return }
            for item in items.reversed() {
                if let index = item.index { store.backlogs.restoreTask(item.task, at: index, inBacklogOf: root) }
            }
        }
        face.links = links([undo], of: notice, inHistory)
        return face
    }

    /// What automations, connections and the Inbox tell: `Show` leads to the thing, `Undo` brings it back.
    private func automationFace(_ told: AutomationNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let words = told.words
        var face = NoticeFace(mark: Self.mark(of: Self.tone(of: told)), title: words.title, text: words.detail)
        let action: NoticeAction
        switch told {
        case .changed, .inboxItem, .callFailed, .signInExpired:
            action = open(Self.showTitle(of: told), of: notice) { [store] in Self.lead(to: told, in: store) }
        case .archived(let item, _, let clearsAnswer):
            action = self.action("Undo", .undo, of: notice, undone: true) { [store] in
                store.inbox.undoArchive(item, clearsAnswer: clearsAnswer)
            }
        case .inboxDeleted(let deletion):
            action = undo(deletion.title, of: notice) { [store] in try await store.inbox.undoDelete(deletion) }
        case .archivedItems(let group):
            action = self.action("Undo", .undo, of: notice, undone: true) { [store] in store.inbox.undoArchive(group) }
        case .inboxDeletedItems(let group):
            action = undo("Deleted items", of: notice) { [store] in
                try await store.inbox.undoDelete(group)
            }
        case .deleted(let deletion):
            action = undo(deletion.name, of: notice) { [store] in try await store.automations.undoDelete(deletion) }
        case .filesDeleted(let deletion):
            action = undo(deletion.name, of: notice) { [store] in try await store.automations.undoDelete(deletion) }
        case .connectionDeleted(let name, _):
            action = undo(name, of: notice) { [store] in try await store.connections.undoDelete(name) }
        case .bound(let change):
            action = undo(change.shownName, of: notice) { [store] in try await store.connections.undoBinding(change) }
        case .movedIntoBound(let move):
            action = undo(ConnectionName.short(of: move.connection), of: notice) { [store] in
                try await store.connections.move(.connection(move.connection), to: move.back)
            }
        }
        face.tab = Self.place(of: told)
        face.links = links([action], of: notice, inHistory)
        return face
    }

    /// What leads the text: the machine whose sign-in expired, `This Mac · Morning digest can't reach it…`; `nil` for
    /// the notice's own source.
    private static func place(of told: AutomationNotice) -> String? {
        guard case .signInExpired(let key, _) = told else { return nil }
        return key.machine.name
    }

    /// What the link of a notice that leads to its thing says.
    private static func showTitle(of told: AutomationNotice) -> String {
        switch told {
        case .callFailed: "Open"
        case .signInExpired: "Sign in…"
        default: "Show"
        }
    }

    /// Takes the user to what `told` tells of; Sign in… of an expired sign-in opens the browser at once, without a
    /// visit to Settings.
    private static func lead(to told: AutomationNotice, in store: AppStore) {
        guard case .signInExpired(let key, _) = told else {
            store.show(told)
            return
        }
        store.connections.signIns.signIn(key.connection, on: key.machine)
    }

    /// An Undo the store may refuse, as when the Trash no longer holds the file: the reason follows in this window.
    private func undo(_ name: String, of notice: Notice, _ work: @escaping () async throws -> Void) -> NoticeAction {
        let place = NoticeStack.of(window)?.place
        return action("Undo", .undo, of: notice, undone: true) { [center] in
            Task {
                do {
                    try await work()
                } catch {
                    let message = NoticeMessage(.error, title: "\(name) not restored", detail: ErrorText.of(error))
                    center.post(.message(message), category: nil, from: notice.source, in: place)
                }
            }
        }
    }

    private static func tone(of told: AutomationNotice) -> NoticeMessage.Tone {
        switch told {
        case .changed: .waiting
        case .callFailed, .signInExpired: .error
        case .inboxItem(_, _, _, let tone): tone
        case .archived, .inboxDeleted, .archivedItems, .inboxDeletedItems, .deleted, .filesDeleted,
            .connectionDeleted, .bound, .movedIntoBound:
            .done
        }
    }

    /// A project's excluded folders changed by the user, with Undo.
    private func excludedFoldersFace(_ change: ExcludedFolderUndo, of notice: Notice, inHistory: Bool) -> NoticeFace {
        var face = NoticeFace(mark: .dot(.done), title: change.title, text: nil)
        let undo = action("Undo", .undo, of: notice, undone: true) { [store] in
            store.preferences.undoExcludedFolders(change)
        }
        face.links = links([undo], of: notice, inHistory)
        return face
    }

    /// The notices of Drakkar itself and the replies to the user's own actions.
    private func appFace(of notice: Notice, inHistory: Bool) -> NoticeFace {
        switch notice.content {
        case .welcome(let message):
            return NoticeFace(mark: .dot(.error), title: message, text: "Remove it from the list or open its new place")
        case .update(let update):
            return updateFace(update, of: notice, inHistory: inHistory)
        case .copied(let title, let detail):
            return NoticeFace(mark: .dot(.done), title: title, text: detail)
        case .terminal(let title, let body):
            var face = NoticeFace(mark: .terminal, title: title, text: body)
            face.links = links(goToTab(of: notice, inHistory: inHistory), of: notice, inHistory)
            return face
        case .flowDeleted(let deletion):
            var face = NoticeFace(mark: .dot(.done), title: deletion.title, text: deletion.detail)
            face.tab = "Settings › Flows"
            let undo = action("Undo", .undo, of: notice, undone: true) { [store] in
                Task { _ = try? await store.flows.deletions.undo(deletion.id) }
            }
            face.links = links([undo], of: notice, inHistory)
            return face
        case .placeRemoved, .projectRemoved, .purgeLeftover:
            return removalFace(of: notice, inHistory: inHistory)
        case .tasksDeleted(let items):
            return deletedTasksFace(items, of: notice, inHistory: inHistory)
        case .automation(let told):
            return automationFace(told, of: notice, inHistory: inHistory)
        case .message(let message):
            var face = NoticeFace(mark: Self.mark(of: message.tone), title: message.title, text: message.detail)
            face.alert = message.alert
            return face
        default:
            return NoticeFace(mark: .dot(.done), title: notice.content.bannerWords.title)
        }
    }

    /// A place taken from a server, or a project's row taken off the list, with Undo that puts it back; what the
    /// purge of a project left, with Show in Finder on this Mac.
    private func removalFace(of notice: Notice, inHistory: Bool) -> NoticeFace {
        switch notice.content {
        case .placeRemoved(let removed):
            var face = NoticeFace(mark: .dot(.done), title: removed.title)
            let undo = action("Undo", .undo, of: notice, undone: true) { [store] in
                Task { await store.placeRemovals.undoPlaceRemovalTellingFailure(removed) }
            }
            face.links = links([undo], of: notice, inHistory)
            return face
        case .projectRemoved(let removed):
            var face = NoticeFace(
                mark: .dot(.done),
                title: removed.title,
                text: removed.detail.isEmpty ? nil : removed.detail
            )
            let undo = action("Undo", .undo, of: notice, undone: true) { [store] in
                store.projectTrash.undoProjectRemoval(removed)
            }
            face.links = links([undo], of: notice, inHistory)
            return face
        case .purgeLeftover(let leftover):
            var face = NoticeFace(mark: .dot(.error), title: leftover.title, text: leftover.detail)
            if let folder = leftover.folder {
                let show = open("Show in Finder", of: notice) {
                    NSWorkspace.shared.activateFileViewerSelecting([FinderPaths.nearestItem(to: folder)])
                }
                face.links = links([show], of: notice, inHistory)
            }
            return face
        default:
            return NoticeFace(mark: .dot(.done), title: notice.content.bannerWords.title)
        }
    }

    static func mark(of tone: NoticeMessage.Tone) -> NoticeMark {
        switch tone {
        case .done: .dot(.done)
        case .waiting: .dot(.waiting)
        case .error: .dot(.error)
        case .working: .pulsingDot(.working)
        case .limit: .dot(.limit)
        case .stopped: .dot(.quiet)
        }
    }

    // MARK: - Agents

    /// The server of the workspace whose tab the notice comes from; `nil` on this Mac.
    private func machine(of notice: Notice) -> MachineSummary? {
        guard let marks = hooks?.machines, let root = notice.source.project, let id = notice.source.tab,
            let project = store.appWindows.project(at: root), let tab = project.tabs.first(where: { $0.id == id })
        else { return nil }
        return marks.machine(of: .workspace(project.workspace(of: tab).path.path))
    }

    private func agentName(of notice: Notice) -> String {
        (notice.source.agent ?? .defaultAgent).name
    }

    /// `claude asks to run · swift test`, `claude finished`, `claude created 3 workspaces`, with Go to tab.
    private func agentFace(_ state: AgentStateNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let name = agentName(of: notice)
        var face: NoticeFace
        switch state.kind {
        case .needsYou:
            if let ask = state.ask {
                let verb = ask.verb.rawValue
                let asks = verb.prefix(1).lowercased() + verb.dropFirst()
                face = NoticeFace(mark: .dot(.waiting), title: "\(name) \(asks)")
                face.text = ask.summary
                face.textIsCode = ask.isCode
            } else {
                face = NoticeFace(mark: .dot(.waiting), title: "\(name) needs you", text: state.body)
            }
        case .finished:
            face = NoticeFace(mark: .dot(.done), title: "\(name) finished")
        case .failed:
            // The body is `Failed · server error`: the title says it failed, the text why.
            let reason = state.body.split(separator: " · ", maxSplits: 1).dropFirst().first.map(String.init)
            face = NoticeFace(mark: .dot(.error), title: "\(name) failed", text: reason)
        case .limit:
            // The body is `Usage limit · resets at 20:20`, or `Usage limit` when the time is not known.
            let reset = state.body.split(separator: " · ", maxSplits: 1).dropFirst().first.map(String.init)
            face = NoticeFace(mark: .dot(.limit), title: "\(name) hit the usage limit", text: reset)
        case .workspacesCreated:
            let parts = state.body.split(separator: " · ", maxSplits: 1).map(String.init)
            face = NoticeFace(
                mark: .agent(notice.source.agent ?? .defaultAgent),
                title: parts.first ?? state.body,
                text: parts.count > 1 ? parts[1] : nil
            )
        }
        let title = state.kind == .workspacesCreated ? "Show" : "Go to tab"
        face.links = links(goToTab(of: notice, inHistory: inHistory, title: title), of: notice, inHistory)
        return face
    }

    /// A machine's news: a moved workspace and a restart with Show, an expired sign-in with Sign in…, a concern with
    /// the link that fixes it, what the servers did while this Mac was away with Show, which a click does too: the
    /// history, where the bell's row of it stands; a lost link and a failed update with Open Machines, a workspace
    /// gone there with Go to tab.
    private func machineFace(_ news: MachineNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let words = news.words
        var face: NoticeFace
        var actions: [NoticeAction] = []
        switch news {
        case .moved, .restarted:
            face = NoticeFace(mark: .dot(news.isMoved ? .done : .error), title: words.title, text: words.detail)
            actions = goToTab(of: notice, inHistory: inHistory, title: "Show")
        case .signInExpired(let machine, _):
            face = NoticeFace(mark: .dot(.error), title: words.title, text: words.detail)
            actions = [open("Sign in…", of: notice) { [weak self] in self?.perform(.signIn(machine), on: machine) }]
        case .attention(let concern):
            face = NoticeFace(mark: .dot(.waiting), title: words.title, text: words.detail)
            let request: MachineAction? =
                switch concern.fix {
                case .signIn: .signIn(concern.machine)
                case .gitAccess: .showKey(concern.machine)
                case .settings: nil
                }
            actions = [open(concern.link, of: notice) { [weak self] in self?.perform(request, on: concern.machine) }]
        case .away(let summary):
            let mark = NoticeMark.dot(summary.waiting > 0 ? .waiting : .done)
            face = NoticeFace(mark: mark, title: summary.title, text: summary.text)
            let show = open("Show", of: notice) { [store] in store.showHistory(of: notice) }
            face.onClick = show.run
            actions = [show]
        case .linkLost(let machine, _), .updateFailed(let machine, _):
            face = NoticeFace(mark: .dot(.error), title: words.title, text: words.detail)
            actions = [open("Open Machines", of: notice) { [weak self] in self?.perform(nil, on: machine) }]
        case .backOnline:
            face = NoticeFace(mark: .dot(.done), title: words.title, text: words.detail)
        case .workspaceLost:
            face = NoticeFace(mark: .dot(.error), title: words.title, text: words.detail)
            actions = goToTab(of: notice, inHistory: inHistory)
        }
        // A machine's news is Drakkar's own: no project or tab line.
        face.project = ""
        face.tab = ""
        face.links = links(actions, of: notice, inHistory)
        return face
    }

    /// Asks `machine` for `request`; `nil` opens Settings › Machines on it.
    private func perform(_ request: MachineAction?, on machine: String) {
        guard let machines = hooks?.machines?.machines else { return }
        if let request {
            machines.perform(request)
        } else {
            machines.selected = machine
            hooks?.perform(.openSettings(page: SettingsPage.machines.rawValue))
        }
    }

    /// Go to tab on a notice of a tab: opens it; in the history only while the tab is still there.
    func goToTab(of notice: Notice, inHistory: Bool, title: String = "Go to tab") -> [NoticeAction] {
        guard let tab = notice.source.tab else { return [] }
        if notice.source.isScratch {
            return [NoticeAction("Open Scratch", role: .open) { [store] in store.goToTab(of: notice) }]
        }
        if inHistory, !store.appWindows.projects.contains(where: { $0.tab(id: tab) != nil }) { return [] }
        return [NoticeAction(title, role: .open) { [store] in store.goToTab(of: notice) }]
    }

    /// `Task added`, `Tasks done ×3` with Show, which a click does too; `Task deleted` with Undo.
    private func backlogFace(_ changes: BacklogNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        var face = NoticeFace(
            mark: .agent(notice.source.agent ?? .defaultAgent),
            title: Self.backlogWords(changes.change, plural: changes.items.count > 1),
            text: changes.items.map(\.task.title).joined(separator: ", ")
        )
        let show = open("Show", of: notice) { [store] in store.backlogs.showBacklog(of: changes) }
        if changes.change == .deleted {
            let undo = action("Undo", .undo, of: notice, undone: true) { [store] in
                store.backlogs.undoBacklog(changes)
            }
            face.links = links([undo], of: notice, inHistory)
        } else {
            face.links = links([show], of: notice, inHistory)
        }
        if changes.shownTask != nil {
            face.toolTip = "Show in Backlog"
            face.onClick = show.run
        }
        return face
    }

    /// `Task added`, `Tasks added`: the count goes after the title as ×N.
    static func backlogWords(_ change: BacklogNotice.Change, plural: Bool) -> String {
        switch change {
        case .added: plural ? "Tasks added" : "Task added"
        case .done: plural ? "Tasks done" : "Task done"
        case .deleted: plural ? "Tasks deleted" : "Task deleted"
        }
    }

    /// `✻ claude added a check · swift test` with Allow, Show and Undo.
    private func flowFace(_ changes: [FlowNotice], of notice: Notice, inHistory: Bool) -> NoticeFace {
        guard let last = changes.last else { return NoticeFace(mark: .agent(.defaultAgent), title: "") }
        // The place line already names the agent's project and tab; a follow-up says what to do.
        var face = NoticeFace(mark: .agent(last.agent), title: last.title, text: last.isProblem ? last.detail : nil)
        // A server's agent has no tab in the window: its place is the agent and its machine, `claude on dev-1`.
        if last.machine != nil, !last.isProblem { face.tab = last.detail }
        var actions: [NoticeAction] = []
        // Allow approves the command the title shows, so the title must show it uncut: the view also leaves Allow out
        // when ×N, the server's label or a history row's time take the room it needs.
        if last.awaitsAllow, NoticeView.titleFits(last.title) {
            let tip = "Turns it on: Drakkar will run this command in every project with this flow"
            var allow = action("Allow", .change, tip: tip, of: notice) { [store] in
                Task { await store.flows.allow(last) }
            }
            allow.needsWholeTitle = true
            actions.append(allow)
        }
        actions.append(
            open("Show", of: notice) { [weak hooks] in hooks?.perform(.showFlow(last.flow, line: last.line)) }
        )
        if changes.contains(where: { $0.change != nil }) {
            actions.append(
                action("Undo", .undo, of: notice, undone: true) { [store] in Task { await store.flows.undo(last) } }
            )
        }
        face.links = links(actions, of: notice, inHistory)
        return face
    }

    /// `✻ Workspaces set up · backend` with Show and Undo; `Workspaces of drakkar aren’t set up` with Ask the
    /// agent, Set up… and Nothing to set up.
    private func workspaceFace(_ shown: WorkspaceNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let project = store.appWindows.projectOrMember(at: shown.project)
        let name = project?.project.name ?? shown.project.lastPathComponent
        let agentMark: NoticeMark = shown.agent.map { .agent($0) } ?? .dot(.waiting)
        var actions: [NoticeAction] = []
        let settings = project.map { project in
            open("Show", of: notice) { [weak self] in self?.openWorkspaceSettings?(project) }
        }
        var face: NoticeFace
        switch shown.kind {
        case .agentSaved:
            face = NoticeFace(mark: agentMark, title: shown.title, text: shown.detail)
            face.toolTip = "Setup and teardown wait for Allow in Workspace settings"
            if let settings { actions.append(settings) }
            actions.append(
                action("Undo", .undo, of: notice, undone: true) { [store] in
                    Task { await store.appNotices.undoWorkspaceSettings(shown) }
                }
            )
        case .notSetUp(let notCopied):
            let detail = notCopied.isEmpty ? shown.detail : "Not copied: \(notCopied.listed)"
            face = NoticeFace(mark: .dot(.waiting), title: shown.title, text: detail)
            if let project {
                let ask = open("Ask \(AgentKind.defaultAgent.name)", of: notice) { SetupAssistant.ask(in: project) }
                actions.append(ask)
                actions.append(open("Set up…", of: notice) { [weak self] in self?.openWorkspaceSettings?(project) })
                actions.append(
                    action("Nothing to set up", .change, tip: "Drakkar will not ask again for \(name)", of: notice) {
                        project.settings.markWorkspaceSetupAnswered()
                    }
                )
            }
        case .undoFailed:
            // A follow-up keeps the agent's mark, as the flow notices' do.
            face = NoticeFace(mark: agentMark, title: shown.title, text: shown.detail)
            if let settings { actions.append(settings) }
        }
        face.links = links(actions, of: notice, inHistory)
        return face
    }

    /// `ws-3 · teardown failed` with Run teardown again, Show full output and Erase anyway; `ws-3 erased` once it is
    /// gone.
    private func teardownFace(_ shown: TeardownNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        var face: NoticeFace
        switch shown.kind {
        case .failed:
            face = NoticeFace(mark: .dot(.waiting), title: shown.title, text: shown.detail)
            face.links = links(teardownLinks(shown.entry, of: notice), of: notice, inHistory)
        case .erased:
            face = NoticeFace(mark: .dot(.done), title: shown.title, text: shown.detail)
        case .leftover:
            face = NoticeFace(mark: .dot(.error), title: shown.title, text: shown.detail)
        }
        if face.project == nil, notice.source.projectName == nil { face.project = shown.project.lastPathComponent }
        return face
    }

    /// Run teardown again, Show full output, Erase anyway: the store replaces the notice with what follows, so
    /// none of them closes it.
    private func teardownLinks(_ entry: TrashedWorktree, of notice: Notice?) -> [NoticeAction] {
        let acted = { [center] in if let notice { center.acted(on: notice.id, closes: false) } }
        return [
            NoticeAction("Run teardown again", role: .change) { [store] in
                acted()
                Task { await store.workspaceTrash.runTeardownAgain(entry) }
            },
            NoticeAction("Show full output", role: .open) { [weak self] in
                acted()
                guard let window = self?.window else { return }
                FailedTeardownOutput.show(entry, in: window)
            },
            NoticeAction("Erase anyway", role: .change, toolTip: FailedTeardownOutput.eraseHint) { [store] in
                acted()
                Task { await store.workspaceTrash.eraseWithoutTeardown(entry) }
            },
        ]
    }

    /// The hook server lost its port, listens again, or agents lost Drakkar's tools.
    private func hookFace(_ kind: HookServerNotice.Kind, of notice: Notice, inHistory: Bool) -> NoticeFace {
        switch kind {
        case .lost(let agent):
            var face = NoticeFace(
                mark: .dot(.error),
                title: Self.lostTitle(agent),
                text: "The hook server stopped; statuses and flow checks pause."
            )
            face.links = links([restartListening(of: notice)], of: notice, inHistory)
            return face
        case .listeningAgain:
            return NoticeFace(
                mark: .dot(.waiting),
                title: "Listening again",
                text: "Agents started earlier still use the old address: restart them to see their status."
            )
        case .toolsUnreachable(let agent, let version):
            // No link: the only way out is a Drakkar update.
            return NoticeFace(
                mark: .dot(.error),
                title: "\(agent.name) can’t use Drakkar’s tools",
                text: Self.toolsUnreachableDetail(agent: agent, version: version)
            )
        }
    }

    private static func lostTitle(_ agent: AgentKind?) -> String {
        "Drakkar lost touch with \(agent?.name ?? "agents")"
    }

    private func restartListening(of notice: Notice? = nil, closes: Bool = true) -> NoticeAction {
        NoticeAction("Restart listening", role: .change) { [store] in
            if let notice { store.noticeCenter.acted(on: notice.id, closes: closes) }
            Task { await store.hookListening.restartListening() }
        }
    }

    /// The text of "… can’t use Drakkar’s tools", with the version of the agent's program when known.
    static func toolsUnreachableDetail(agent: AgentKind, version: String?) -> String {
        let program = version.map { "\(agent.productName) \($0)" } ?? "This \(agent.productName)"
        return "\(program) stopped filling in Drakkar’s settings for its tools. "
            + "Agents can’t create or merge workspaces until Drakkar is updated."
    }

    /// `claude made changes ×6` with the kinds and their ×N; Show opens the history, where each is a row.
    private func burstFace(_ burst: NoticeBurst, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let agent = notice.source.agent ?? .defaultAgent
        let kinds = burst.members.map { member in
            let words: String =
                switch member.content {
                case .backlog(let changes): Self.backlogWords(changes.change, plural: member.count > 1)
                default: member.content.bannerWords.title
                }
            return member.count > 1 ? "\(words) ×\(member.count)" : words
        }
        var face = NoticeFace(
            mark: .agent(agent),
            title: "\(agent.name) made changes",
            text: kinds.joined(separator: " · ")
        )
        let show = open("Show", of: notice) { [store] in store.showHistory(of: notice) }
        face.links = links([show], of: notice, inHistory)
        return face
    }

    /// `gopls is not installed` with the command that installs it, Install in terminal and Copy command;
    /// `gopls stopped` with why.
    private func serverFace(_ server: LanguageServerNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        switch server {
        case .stopped(let name, let reason):
            return NoticeFace(mark: .dot(.error), title: "\(name) stopped", text: reason)
        case .notInstalled(let name, let message):
            var face = NoticeFace(mark: .dot(.waiting), title: "\(name) is not installed")
            guard let install = LanguageServerInstall(notInstalledMessage: message) else { return face }
            let command = install.instruction
            face.text =
                install == .xcode
                ? "It ships with Xcode. Install the command line tools with \(command)"
                : "Install it with \(command)"
            var actions: [NoticeAction] = []
            if let project = project(of: notice), hooks?.app != nil {
                let install = open("Install in terminal", of: notice) { [weak hooks] in
                    hooks?.perform(.installInTerminal(project, command: command))
                }
                actions.append(install)
            }
            actions.append(
                open("Copy command", of: notice) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
            )
            face.links = links(actions, of: notice, inHistory)
            return face
        }
    }

    // MARK: - Links

    /// A link that changes something, or Undo and Retry: it runs `body` and tells the center the user acted.
    ///
    /// - Parameters:
    ///   - title: The link's words.
    ///   - role: How long it works.
    ///   - tip: Its tooltip.
    ///   - notice: The notice it is on.
    ///   - undone: True for an Undo: the history row says `Undone` from then on.
    ///   - closes: False for a link that leaves the notice on screen, such as one the store replaces.
    ///   - body: What it does.
    /// - Returns: The link.
    func action(
        _ title: String,
        _ role: NoticeAction.Role,
        tip: String? = nil,
        of notice: Notice,
        undone: Bool = false,
        closes: Bool = true,
        _ body: @escaping () -> Void
    ) -> NoticeAction {
        NoticeAction(title, role: role, toolTip: tip) { [center] in
            body()
            center.acted(on: notice.id, undone: undone, closes: closes)
        }
    }

    /// A link whose work goes on after the click, such as Retry: `running` stands in its place and the notice's
    /// other actions wait until `body` returns.
    ///
    /// - Parameters:
    ///   - title: The link's words.
    ///   - running: The words in its place while `body` runs, such as `Retrying…`.
    ///   - role: How long it works.
    ///   - notice: The notice it is on.
    ///   - body: What it does: true once it went through and told its outcome in a notice of its own, which
    ///     spends the notice's actions; false lets the link run again.
    /// - Returns: The link.
    func action(
        _ title: String,
        running: String,
        _ role: NoticeAction.Role,
        of notice: Notice,
        _ body: @escaping () async -> Bool
    ) -> NoticeAction {
        let id = notice.id
        var link = action(title, role, of: notice) { [center] in
            center.setActionWork(.running, of: id)
            Task {
                let done = await body()
                center.setActionWork(done ? .done : nil, of: id)
            }
        }
        link.runningTitle = running
        return link
    }

    /// A link that leads somewhere, such as Show: it closes the notice.
    func open(_ title: String, tip: String? = nil, of notice: Notice, closes: Bool = true, _ body: @escaping () -> Void)
        -> NoticeAction
    {
        action(title, .open, tip: tip, of: notice, closes: closes, body)
    }

    /// The row of links of `notice`: Undo, Retry and the links that change something only while its actions
    /// are live, Undo replaced by `Undone` once it ran, a link whose work goes on by its words, such as
    /// `Retrying…`; a history row shows the time Undo and Retry have left.
    func links(_ actions: [NoticeAction], of notice: Notice, _ inHistory: Bool) -> [NoticeLinkItem] {
        let live = center.actionsLive(notice)
        var items: [NoticeLinkItem] = []
        for action in actions {
            if action.role == .open {
                items.append(.link(action))
                continue
            }
            if notice.actionWork == .running {
                if let running = action.runningTitle { items.append(.note(running)) }
                continue
            }
            if notice.isUndone, action.role == .undo {
                if action.title == "Undo" { items.append(.note("Undone")) }
                continue
            }
            guard live else { continue }
            let left = inHistory && action.role == .undo ? center.actionTimeLeft(notice).map(Self.clock) : nil
            items.append(.link(action, timeLeft: left))
        }
        return items
    }

    /// `1:52`: minutes and seconds, rounded up.
    static func clock(_ left: Duration) -> String {
        let (seconds, attoseconds) = left.components
        let whole = max(0, Int(seconds) + (attoseconds > 0 ? 1 : 0))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }
}
