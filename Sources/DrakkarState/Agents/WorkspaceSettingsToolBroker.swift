import DrakkarModel
import DrakkarServices
import Foundation

/// Answers the workspace settings tools of Drakkar's MCP server (`WorkspaceSettingsMCPTools`).
///
/// The caller is only the pane named by `X-Drakkar-Agent` (`AppStore.place(ofAgent:)`); an unknown
/// pane gets an error result. The settings are those of that pane's project, or in a folder of several
/// repositories those of the project `project` names (a hidden member store), saved where that project
/// keeps them. An agent's setup, full setup and teardown never become the user's own commands: a change of them is a
/// request (``ProjectPreferences/commandsRequest``), and what works goes on working, in Drakkar and in
/// `.drakkar/workspace/workspace.json` alike, until the user's Allow in Workspace settings. The copy list applies
/// at once, its copied and synced lines alike; a preset the agent does not name keeps its mode. A synced
/// line git sees but does not track is saved and waits for Allow too, which keeps it out of git on this
/// Mac (``ProjectPreferences/pendingLines``), and so does a copied line that brings files git sees: until
/// then new workspaces and agent copies do not get those. One git tracks, a pattern or a path the project
/// lacks is not synced, nor is `.drakkar/workspace/` saved, which Drakkar keeps out of git or not and brings itself;
/// the answer names them. On a project on several machines the agent may ask for lines every machine keeps the same
/// (`shared`): each waits for the user's Allow on the machine it asked (``ProjectPreferences/pendingSharedList``), shared
/// and synced only then; what each machine keeps its own is refused, and no shared line is ever taken back.
/// A folder without git has no commands of its own, its copy list takes only entries
/// on its first level, and each one path there syncs at once. Each save is remembered for Undo and shown as a notice in
/// the window of the caller's pane, unless Workspace settings show that project and the change.
///
/// `workspace_settings`, `workspace_setup_guide`, `run_workspace_setup` and `try_workspace_setup` this Mac's host
/// answers, reading the files, the preferences and the last runs itself, told what only the window holds
/// (`SettingsToolFacts`, `WorkspaceRowsFacts`): the workspaces it lists and what runs in each. The setup the host decides
/// `run_workspace_setup` runs the window starts, as Run again on the Setup failed strip does, or the full setup, as Run
/// full setup does; in a workspace of several repositories each project's, through the folder's
/// ``WorkspaceSetups/runGroupSetup(at:projects:waiter:)``. The trial workspace of `try_workspace_setup` the window
/// makes as it makes the user's, and shows the host's Delete of it as its own.
@MainActor
final class WorkspaceSettingsToolBroker {
    weak var app: (any WorkspaceSettingsToolApp)?
    /// Names and finds workspaces as the workspace tools do.
    let workspaces: AgentWorkspaceBroker

    init(app: any WorkspaceSettingsToolApp, workspaces: AgentWorkspaceBroker) {
        self.app = app
        self.workspaces = workspaces
    }

    /// Where the calling agent runs, which agent it is, and whose settings it asks about.
    struct Caller {
        /// The project whose settings the tool reads or changes: the pane's own, or in a folder of several
        /// repositories the project `project` names.
        let project: ProjectStore
        // swiftlint:disable:previous whole_store_carried - carries the project the tool reads and changes
        /// The project of the pane: the folder's own in a folder of several repositories.
        let place: ProjectStore
        // swiftlint:disable:previous whole_store_carried - carries the project of the caller's pane
        let tab: TabModel
        let agent: AgentKind
        let agentID: String
        var root: URL { project.project.root }
    }

    /// What a save changed: the Undo, `nil` when nothing changed, and the answer for the agent.
    struct Saved {
        let undo: WorkspaceSettingsUndo?
        var note: String
        /// The agent's lines that wait for the user's Allow after the save: not a line that was the user's own
        /// in that mode before it, which the save keeps unmarked unless git now sees more files of it.
        let waiting: [CopyRow]
    }

    /// `.drakkar/workspace/workspace.json` as read before the save: what it holds, and its bytes, which the write
    /// expects to find still.
    struct ReadFile {
        let config: WorkspaceConfig
        let bytes: Data
    }

    /// Runs workspace settings tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let app, let found = app.place(ofAgent: agentID) else {
            return AgentWorkspaceBroker.noPane(agentID)
        }
        if tool == WorkspaceSettingsMCPTools.workspaceSettings
            || tool == WorkspaceSettingsMCPTools.workspaceSetupGuide
        {
            return await askHost(tool, arguments, agentID: agentID, place: found.project, app: app)
        }
        // The agent may have just edited the files: what the tools read and compare is how they are now.
        for project in [found.project] + found.project.members { await project.settings.reload() }
        // Re-check after await: the pane may have closed meanwhile, or moved to another workspace's tab.
        guard let place = app.place(ofAgent: agentID) else {
            return AgentWorkspaceBroker.noPane(agentID)
        }
        let caller = Caller(
            project: place.project,
            place: place.project,
            tab: place.tab,
            agent: place.pane.kind,
            agentID: agentID
        )
        switch tool {
        case WorkspaceSettingsMCPTools.saveWorkspaceSettings:
            return await saveTool(arguments, app: app, for: caller)
        case WorkspaceSettingsMCPTools.runWorkspaceSetup:
            return await runSetup(arguments, for: caller, agentID: agentID, app: app)
        case WorkspaceSettingsMCPTools.tryWorkspaceSetup:
            return await trySetup(arguments, for: caller, agentID: agentID, app: app)
        default:
            return .error(DrakkarMCPTools.noTool(tool))
        }
    }

    /// `save_workspace_settings`, for the project its arguments name.
    private func saveTool(
        _ arguments: [String: JSONValue],
        app: any WorkspaceSettingsToolApp,
        for caller: Caller
    ) async -> MCPToolResult {
        let parsed: WorkspaceSettingsArguments
        switch WorkspaceSettingsArguments.parse(arguments) {
        case .success(let value): parsed = value
        case .failure(let error): return .error(error.message)
        }
        switch Self.settingsCaller(caller, project: parsed.project) {
        case .success(let target): return await save(parsed, app: app, for: target)
        case .failure(let refusal): return .error(refusal.message)
        }
    }

    /// The caller asking about the project `name` of its pane's folder of several repositories, or about its
    /// pane's project without one; why not, when no such project is there.
    static func settingsCaller(_ caller: Caller, project name: String?) -> Result<Caller, Refusal> {
        switch projectStore(named: name, in: caller.place) {
        case .success(let store):
            return .success(
                Caller(
                    project: store,
                    place: caller.place,
                    tab: caller.tab,
                    agent: caller.agent,
                    agentID: caller.agentID
                )
            )
        case .failure(let refusal):
            return .failure(refusal)
        }
    }

    /// The store of the project `name` names in the folder of several repositories `place`, `place` itself
    /// for its root or without a name; why not, when `place` has no such project.
    static func projectStore(named name: String?, in place: ProjectStore) -> Result<ProjectStore, Refusal> {
        guard let name else { return .success(place) }
        let projects = place.repository.projects
        guard !projects.isEmpty else {
            if name.caseInsensitiveCompare(place.project.name) == .orderedSame { return .success(place) }
            return .failure(Refusal(message: WorkspaceSettingsWords.onlyForFolders(place.project.name)))
        }
        guard let found = projects.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return .failure(Refusal(message: unknownProject(name, in: place)))
        }
        if found.isRoot { return .success(place) }
        guard let store = place.projectStore(at: found.path) else {
            return .failure(Refusal(message: WorkspaceSettingsWords.stillReading(found.name)))
        }
        return .success(store)
    }

    /// The refusal of a project name the folder of several repositories `place` does not have.
    static func unknownProject(_ name: String, in place: ProjectStore) -> String {
        WorkspaceSettingsWords.unknownProject(
            name,
            in: place.project.name,
            projects: place.repository.projects.map(\.name)
        )
    }

    private func save(
        _ arguments: WorkspaceSettingsArguments,
        app: any WorkspaceSettingsToolApp,
        for caller: Caller
    ) async -> MCPToolResult {
        if let refusal = await Self.plainFolderRefusal(of: arguments, for: caller) { return .error(refusal) }
        var dropped = arguments.shared.map(\.path).filter(WorkspaceConfig.namesDrakkarFolder)
        var waiting = Waiting()
        switch sharedAsk(arguments.shared, app: app, for: caller) {
        case .success(let ask): waiting.shared = ask
        case .failure(let refusal): return .error(refusal.message)
        }
        var arguments = arguments
        var synced = SyncedLines()
        if case .set(let patterns) = arguments.copy {
            dropped += (patterns + arguments.synced).filter(WorkspaceConfig.namesDrakkarFolder)
            let candidates = arguments.synced.filter { !WorkspaceConfig.namesDrakkarFolder($0) }
            synced = await Self.sorted(candidates, for: caller)
            let copied = patterns.filter { !WorkspaceConfig.namesDrakkarFolder($0) }
            arguments.copy = .set(copied)
            arguments.synced = synced.saved
            let shown = await Self.visibleFiles(of: caller.project.settings.snapshot().copy, for: caller)
            waiting.files = await Self.visibleFiles(of: copied, for: caller)
            waiting.widened = Set(
                copied.filter { line in
                    !Set(waiting.files[line] ?? []).isSubset(of: shown[line] ?? [])
                }
            )
            waiting.rows =
                synced.waiting.map { CopyRow(path: WorkspaceCopyList.normalizedPath($0), mode: .sync) }
                + copied.filter { waiting.files[$0] != nil }.map { CopyRow(path: $0, mode: .copy) }
        }
        var saved: Saved
        let folderNote: String?
        do {
            // As `ProjectWorkspaceSettings.read`: a file that is a JSON object holds the settings.
            let bytes = try await caller.project.settings.readFiles().configToChange()
            if let bytes, let config = try? WorkspaceConfig.decode(bytes) {
                saved = try await saveToFile(
                    arguments,
                    waiting: waiting,
                    file: ReadFile(config: config, bytes: bytes),
                    app: app,
                    for: caller
                )
                let sharing = await caller.project.settings.workspaceFileSharing()
                folderNote = Self.fileFolderNote(await caller.project.settings.drakkarFolder(), sharing: sharing)
            } else {
                saved = saveOnThisMac(arguments, waiting: waiting, app: app, for: caller)
                let folder = await caller.project.settings.keepDrakkarFolderOutOfGit()
                folderNote = folder.isUntracked ? Self.carriedOnThisMac : nil
            }
        } catch {
            return .error(Self.text(of: error))
        }
        if let undo = saved.undo {
            caller.project.settings.revision += 1
            let change = app.settingsToolNotices.rememberWorkspaceSettings(undo, in: caller.root)
            notify(change, app: app, for: caller)
        }
        let asksNew = ask(arguments, app: app, for: caller)
        if !asksNew, saved.undo == nil { saved.note = Self.unchanged }
        let sent = [arguments.setup, arguments.fullSetup, arguments.teardown].contains { $0 != .unchanged }
        // Read after the save: what waits also tells an agent that sent it again.
        let asked = sent ? caller.project.settings.snapshot().asked : nil
        saved.note = [saved.note, asked.map(WorkspaceSettingsWords.askedNote)].compactMap(\.self)
            .filter { !$0.isEmpty }.joined(separator: " ")
        let answer = Self.answer(saved, waiting: waiting, dropped: dropped, synced: synced, folderNote: folderNote)
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: answer))
    }

    /// Asks the user for the agent's change of the commands and shows it, unless the open Workspace settings do; a
    /// second change builds on the one that waits.
    ///
    /// - Returns: False when it asks for nothing new.
    private func ask(
        _ arguments: WorkspaceSettingsArguments,
        app: any WorkspaceSettingsToolApp,
        for caller: Caller
    ) -> Bool {
        let settings = caller.project.settings
        let waiting = settings.preferences.commandsRequest
        let current = settings.snapshot()
        let change = WorkspaceCommandsChange.asking(
            [.setup: arguments.setup, .fullSetup: arguments.fullSetup, .teardown: arguments.teardown],
            over: WorkspaceCommands(setup: current.setup, teardown: current.teardown, fullSetup: current.fullSetup),
            besides: waiting?.change
        )
        guard change != waiting?.change else { return false }
        let origin = app.requestOrigin(of: caller.agent, agentID: caller.agentID, machine: nil)
        settings.ask(change, by: AgentChangeAuthor(agent: caller.agent, place: origin.place, savedAt: .now))
        guard let asked = settings.snapshot().asked, settings.openCount == 0 else { return true }
        // The place of the notice is the pane's, the folder for a project of several repositories.
        let project = caller.project === caller.place ? "" : " of \(caller.project.project.name)"
        let notice = AgentRequestNotice(
            id: asked.request.id,
            subject: .workspaceCommands(project: caller.root),
            agent: caller.agent,
            title: asked.text.title(by: caller.agent, of: asked.names + project),
            place: origin.words(of: caller.agent)
        )
        app.settingsToolNotices.show(notice, from: origin.source, in: origin.window)
        return true
    }

    /// Saves the agent's copy list and the lines it asks every machine to share in the preferences.
    ///
    /// The copy list replaces the user's, presets it does not name aside, and
    /// the lines of `waiting`, but those already the user's own and not widened, wait in
    /// ``ProjectPreferences/pendingLines``.
    /// Beside an agent's copy-list file, which
    /// holds the copied lines new workspaces get, the copied ones do not.
    private func saveOnThisMac(
        _ arguments: WorkspaceSettingsArguments,
        waiting: Waiting,
        app: any WorkspaceSettingsToolApp,
        for caller: Caller
    ) -> Saved {
        let widened = waiting.widened
        let before = app.preferencesApp.preferences(for: caller.root)
        var after = before
        after.workspaceSetupAnswered = true
        after.pendingSharedList = Self.asking(
            waiting.shared.asked,
            besides: before.pendingSharedList,
            shared: before.sharedCopyList
        )
        // Without the project file a repository's copy list is an agent's copy-list file's: `copyPaths` waits
        // behind it.
        let listFile = caller.project.settings.snapshot().copyListFile
        let waiting = listFile == nil ? waiting.rows : waiting.rows.filter { $0.mode == .sync }
        if case .set(let copied) = arguments.copy {
            let agents = caller.project.services.agents
            let old = WorkspaceCopyList(
                stored: before.copyPaths ?? agents.defaultCopy,
                sync: before.syncPaths,
                removedPresets: before.removedPresets,
                agents: agents
            )
            // The agent's lines are the machine's own: one every machine shares stays shared, named or not.
            let list = old.replacingLines(copied: copied, synced: arguments.synced)
                .without(before.sharedCopyList ?? SharedCopyList())
            after.copyPaths = list.copied == agents.defaultCopy ? nil : list.copied
            after.syncPaths = list.synced
            after.removedPresets = list.removedPresets
            after.pendingLines =
                Self.marks(before.pendingLines, old: old, saved: list, waiting: waiting, widened: widened)
        }
        caller.project.updatePreferences { $0 = after }
        let previous = WorkspaceSettingsFields(before)
        let written = WorkspaceSettingsFields(after)
        let marked = waiting.filter { after.pendingLines.contains($0.path) }
        guard previous != written else { return Saved(undo: nil, note: Self.unchanged, waiting: marked) }
        let isListed = arguments.copy != .unchanged
        let note =
            isListed
            ? listFile.map(Self.savedBeside(copyListFile:)) ?? Self.savedOnThisMac(waits: !marked.isEmpty) : ""
        return Saved(undo: .preferences(previous: previous, written: written), note: note, waiting: marked)
    }

    /// Why a folder of several repositories without git does not take `arguments`, `nil` when it does or
    /// the caller's project is no such folder: it has no commands of its own, and its workspaces take only
    /// entries on its first level.
    private static func plainFolderRefusal(of arguments: WorkspaceSettingsArguments, for caller: Caller) async
        -> String?
    {
        let folder = caller.project
        guard folder.owner == nil, folder.repository.isMultiRepo, !folder.repository.isGit else { return nil }
        let projects = folder.repository.projects
        if arguments.setup != .unchanged || arguments.fullSetup != .unchanged || arguments.teardown != .unchanged {
            return "\(folder.project.name) has no setup, full setup or teardown of its own: its workspaces only "
                + "copy or sync its files. Pass project to save a project's commands: "
                + "\(WorkspaceTaskArguments.list(projects.map(\.name)))."
        }
        guard case .set(let copied) = arguments.copy else { return nil }
        var settings = ProjectWorkspaceSettings(
            copy: folder.settings.snapshot().copy,
            sync: folder.settings.snapshot().sync,
            removedPresets: folder.settings.snapshot().removedPresets,
            agents: folder.services.agents
        )
        let list = settings.copyList.replacingLines(copied: copied, synced: arguments.synced)
        (settings.copy, settings.sync, settings.removedPresets) = (list.copied, list.synced, list.removedPresets)
        let refused = await folder.services.worktrees.refusedRootCopies(
            of: folder.project.root,
            projects: projects.map(\.path),
            settings: settings
        )
        .filter { copied.contains($0) || arguments.synced.contains($0) }
        guard !refused.isEmpty else { return nil }
        return "Nothing was saved: \(WorkspaceTaskArguments.list(refused)): \(PlainRootCopies.nestedReason). Name "
            + "the folder on the first level instead, such as `\(refused[0].prefix { $0 != "/" })/`."
    }

    /// Shows the save in the window of the caller's pane, unless its Workspace settings show the project.
    private func notify(_ change: UUID, app: any WorkspaceSettingsToolApp, for caller: Caller) {
        guard caller.project.settings.openCount == 0,
            case .project(let window)? = app.noticeWindow(for: caller.place)
        else { return }
        // The workspace (its branch's name), not the tab: a tab may be titled "workspace setup".
        let workspace = caller.place.workspace(of: caller.tab)
        let name = workspace.isMain ? caller.place.mainName : workspace.name
        let project = caller.project.project.name
        app.settingsToolNotices.showWorkspaceNotice(
            WorkspaceNotice(
                windowID: window,
                project: caller.root,
                agent: caller.agent,
                kind: .agentSaved(change: change),
                title: "Workspaces set up · \(project)",
                detail: "\(project) · \(name)"
            ),
            from: caller.place.noticeSource(of: caller.tab, agent: caller.agent)
        )
    }
}
