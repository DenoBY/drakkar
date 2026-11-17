import DrakkarModel
import DrakkarServices
import Foundation

/// Answers the workspace settings tools of Drakkar's MCP server (`WorkspaceSettingsMCPTools`).
///
/// The caller is only the pane named by `X-Drakkar-Agent` (`AppStore.place(ofAgent:)`); an unknown
/// pane gets an error result. The settings are those of that pane's project, or in a folder of several
/// repositories those of the project `project` names (a hidden member store), saved where that project
/// keeps them. An agent's setup, full setup and teardown never become the user's own commands: on this Mac
/// they go to ``ProjectPreferences/pendingCommands``, each on its own, while one the agent left out or sent as
/// the user's text stays the user's; in `.drakkar/workspace/workspace.json` they run only once approved,
/// as the file's always do; either way they wait for Allow in Workspace settings. The copy list applies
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
/// `workspace_settings` reads the settings and the last runs and changes nothing; in a folder of several
/// repositories without `project` it sums up the folder and each project. `workspace_setup_guide` gives the
/// rules of a good setup. `run_workspace_setup` runs a setup the user allowed again, as Run again on the
/// Setup failed strip does, or the full setup, as Run full setup does; in a workspace of several
/// repositories each project's, through the folder's ``ProjectStore/runGroupSetup(at:projects:)``.
/// `try_workspace_setup` makes a trial workspace, runs its setup and deletes it.
@MainActor
final class WorkspaceSettingsToolBroker {
    weak var app: AppStore?
    /// Names and finds workspaces as the workspace tools do.
    let workspaces: AgentWorkspaceBroker
    /// How long `run_workspace_setup` and `try_workspace_setup` wait for the setup before they answer that
    /// it still runs: within the MCP request's two minutes.
    var setupAnswerLimit: Duration = .seconds(100)
    /// The trials `try_workspace_setup` started, by the normalized root of the project tried: running, or
    /// ended with no call told the outcome yet.
    var trials: [String: SetupTrial] = [:]

    init(app: AppStore, workspaces: AgentWorkspaceBroker) {
        self.app = app
        self.workspaces = workspaces
    }

    /// Where the calling agent runs, which agent it is, and whose settings it asks about.
    struct Caller {
        /// The project whose settings the tool reads or changes: the pane's own, or in a folder of several
        /// repositories the project `project` names.
        let project: ProjectStore
        /// The project of the pane: the folder's own in a folder of several repositories.
        let place: ProjectStore
        let tab: TabModel
        let agent: AgentKind
        var root: URL { project.project.root }
    }

    /// What a save changed: the Undo, `nil` when nothing changed, and the answer for the agent.
    private struct Saved {
        let undo: WorkspaceSettingsUndo?
        let note: String
        /// The agent's lines that wait for the user's Allow after the save: not a line that was the user's own
        /// in that mode before it, which the save keeps unmarked unless git now sees more files of it.
        let waiting: [CopyRow]
    }

    /// `.drakkar/workspace/workspace.json` as read before the save: what it holds, and its bytes, which the write
    /// expects to find still.
    private struct ReadFile {
        let config: WorkspaceConfig
        let bytes: Data
    }

    /// The agent's synced lines as the main checkout's git sees them.
    private struct SyncedLines {
        /// The lines saved, in the agent's order: those git ignores and those that wait for Allow.
        var saved: [String] = []
        /// The lines git sees but does not track: saved, they wait for the user's Allow.
        var waiting: [String] = []
        /// The lines not saved, each with why.
        var refused: [(path: String, reason: String)] = []
    }

    /// The lines an agent's save asks every machine to keep the same.
    private struct SharedAsk {
        /// The lines asked for that wait now: not shared yet.
        var asked: [CopyRow] = []
        /// The lines asked for that every machine shares already.
        var already: [String] = []
    }

    /// The lines of an agent's save git sees files of, which wait for the user's Allow unless already the
    /// user's own and not ``widened``: the synced ones, normalized, and the copied ones as written with their
    /// files.
    private struct Waiting {
        var rows: [CopyRow] = []
        /// The files git sees of each copied line of ``rows``.
        var files: [String: [String]] = [:]
        /// The copied lines of ``rows`` git now sees more files of than before the save: such a line waits
        /// even if it was the user's own, as when the agent drops `!.env.secret` beside `.env*`.
        var widened: Set<String> = []
        /// The lines the save asks every machine to keep the same.
        var shared = SharedAsk()
    }

    /// Runs workspace settings tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let app, let found = app.place(ofAgent: agentID), found.pane.retirement == nil else {
            return AgentWorkspaceBroker.noPane(agentID)
        }
        // The agent may have just edited the files: what the tools read and compare is how they are now.
        for project in [found.project] + found.project.members { await project.reloadWorkspaceSettings() }
        // Re-check after await: the pane may have closed or retired meanwhile, or moved to another workspace's tab.
        guard let place = app.place(ofAgent: agentID), place.pane.retirement == nil else {
            return AgentWorkspaceBroker.noPane(agentID)
        }
        let caller = Caller(project: place.project, place: place.project, tab: place.tab, agent: place.pane.kind)
        switch tool {
        case WorkspaceSettingsMCPTools.saveWorkspaceSettings:
            return await saveTool(arguments, app: app, for: caller)
        case WorkspaceSettingsMCPTools.workspaceSettings:
            return await readTool(arguments, app: app, for: caller)
        case WorkspaceSettingsMCPTools.runWorkspaceSetup:
            return await runSetup(arguments, for: caller)
        case WorkspaceSettingsMCPTools.tryWorkspaceSetup:
            return await trySetup(arguments, for: caller, agentID: agentID)
        case WorkspaceSettingsMCPTools.workspaceSetupGuide:
            if let unknown = arguments.keys.sorted().first {
                return .error("`\(unknown)` is not an argument: \(tool) takes none.")
            }
            let folderOfSeveral = AgentWorkspaceBroker.rootProjects(of: caller.place) != nil
            let agents = caller.project.services.agents
            return MCPToolResult(text: WorkspaceSetupGuide.guide(folderOfSeveral: folderOfSeveral, agents: agents))
        default:
            return .error("Drakkar has no tool \(tool).")
        }
    }

    /// `save_workspace_settings`, for the project its arguments name.
    private func saveTool(_ arguments: [String: JSONValue], app: AppStore, for caller: Caller) async -> MCPToolResult {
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

    /// `workspace_settings`: the project's settings, or the folder's summary without `project`.
    private func readTool(_ arguments: [String: JSONValue], app: AppStore, for caller: Caller) async -> MCPToolResult {
        if let unknown = arguments.keys.sorted().first(where: { $0 != "project" }) {
            return .error(
                "`\(unknown)` is not an argument: \(WorkspaceSettingsMCPTools.workspaceSettings) takes only project."
            )
        }
        let named: String?
        switch WorkspaceSettingsArguments.project(arguments["project"]) {
        case .success(let name): named = name
        case .failure(let error): return .error(error.message)
        }
        if named == nil, AgentWorkspaceBroker.rootProjects(of: caller.place) != nil {
            return await readFolderSummary(app: app, for: caller)
        }
        switch Self.settingsCaller(caller, project: named) {
        case .success(let target): return await readSettings(app: app, for: target)
        case .failure(let refusal): return .error(refusal.message)
        }
    }

    /// The caller asking about the project `name` of its pane's folder of several repositories, or about its
    /// pane's project without one; why not, when no such project is there.
    static func settingsCaller(_ caller: Caller, project name: String?) -> Result<Caller, Refusal> {
        switch projectStore(named: name, in: caller.place) {
        case .success(let store):
            return .success(Caller(project: store, place: caller.place, tab: caller.tab, agent: caller.agent))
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
            return .failure(Refusal(message: "Drakkar is still reading \(found.name); try again in a moment."))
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

    private func save(_ arguments: WorkspaceSettingsArguments, app: AppStore, for caller: Caller) async
        -> MCPToolResult
    {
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
            synced = await Self.sorted(candidates, app: app, for: caller)
            let copied = patterns.filter { !WorkspaceConfig.namesDrakkarFolder($0) }
            arguments.copy = .set(copied)
            arguments.synced = synced.saved
            let shown = await Self.visibleFiles(of: caller.project.workspaceSettings().copy, app: app, for: caller)
            waiting.files = await Self.visibleFiles(of: copied, app: app, for: caller)
            waiting.widened = Set(
                copied.filter { line in
                    !Set(waiting.files[line] ?? []).isSubset(of: shown[line] ?? [])
                }
            )
            waiting.rows =
                synced.waiting.map { CopyRow(path: WorkspaceCopyList.normalizedPath($0), mode: .sync) }
                + copied.filter { waiting.files[$0] != nil }.map { CopyRow(path: $0, mode: .copy) }
        }
        let saved: Saved
        let folderNote: String?
        do {
            // As `ProjectWorkspaceSettings.read`: a file that is a JSON object holds the settings.
            let bytes = try await caller.project.readWorkspaceSettingsFiles().configToChange()
            if let bytes, let config = try? WorkspaceConfig.decode(bytes) {
                saved = try await saveToFile(
                    arguments,
                    waiting: waiting,
                    file: ReadFile(config: config, bytes: bytes),
                    app: app,
                    for: caller
                )
                let sharing = await caller.project.workspaceFileSharing()
                folderNote = Self.fileFolderNote(await caller.project.drakkarFolder(), sharing: sharing)
            } else {
                saved = saveOnThisMac(arguments, waiting: waiting, app: app, for: caller)
                let folder = await caller.project.keepDrakkarFolderOutOfGit()
                folderNote = folder.isUntracked ? Self.carriedOnThisMac : nil
            }
        } catch {
            return .error(Self.text(of: error))
        }
        if let undo = saved.undo {
            caller.project.workspaceConfigRevision += 1
            let change = app.rememberWorkspaceSettings(undo, in: caller.root)
            notify(change, app: app, for: caller)
        }
        let answer = Self.answer(saved, waiting: waiting, dropped: dropped, synced: synced, folderNote: folderNote)
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: answer))
    }

    /// The answer of a save: what it did, the lines left out, those that wait for Allow and why, those shared
    /// already, and the synced lines not saved.
    private static func answer(
        _ saved: Saved,
        waiting: Waiting,
        dropped: [String],
        synced: SyncedLines,
        folderNote: String?
    ) -> JSONValue {
        let asked = waiting.shared
        let sharedNote = asked.asked.isEmpty ? nil : WorkspaceSettingsWords.sharedSavedNote
        let note = [saved.note, sharedNote, folderNote].compactMap(\.self).filter { !$0.isEmpty }
            .joined(separator: " ")
        var json: [String: JSONValue] = ["note": .string(note)]
        if !dropped.isEmpty { json["dropped"] = .array(dropped.map(JSONValue.string)) }
        let waitingEntries =
            saved.waiting.map { waitingEntry($0, files: waiting.files[$0.path] ?? []) }
            + asked.asked.map(sharedWaitingEntry)
        if !waitingEntries.isEmpty { json["waiting"] = .array(waitingEntries) }
        if !asked.already.isEmpty { json["already_shared"] = .array(asked.already.map(JSONValue.string)) }
        if !synced.refused.isEmpty {
            json["not_synced"] = .array(
                synced.refused.map { line in .object(["path": .string(line.path), "reason": .string(line.reason)]) }
            )
        }
        return .object(json)
    }

    /// Saves the agent's settings in the preferences.
    ///
    /// Each command the agent changed waits in ``ProjectPreferences/pendingCommands``, beside the user's
    /// own, which stay as they are; the copy list replaces the user's, presets it does not name aside, and
    /// the lines of `waiting`, but those already the user's own and not widened, wait in
    /// ``ProjectPreferences/pendingLines``.
    /// Beside an agent's copy-list file, which
    /// holds the copied lines new workspaces get, the copied ones do not.
    private func saveOnThisMac(
        _ arguments: WorkspaceSettingsArguments,
        waiting: Waiting,
        app: AppStore,
        for caller: Caller
    ) -> Saved {
        let widened = waiting.widened
        let before = app.preferences(for: caller.root)
        var after = before
        after.workspaceSetupAnswered = true
        after.pendingSharedList = Self.asking(
            waiting.shared.asked,
            besides: before.pendingSharedList,
            shared: before.sharedCopyList
        )
        for command in PendingWorkspaceCommands.Command.allCases {
            let own = WorkspaceConfig.normalizedCommand(
                command.pick(
                    setup: before.setupCommand,
                    teardown: before.teardownCommand,
                    fullSetup: before.fullSetupCommand
                )
            )
            // The command as the box shows it, `nil` for one waiting to go: one left out keeps waiting or
            // stays the user's.
            var current = own
            if let pending = before.pendingCommands {
                current = WorkspaceConfig.normalizedCommand(pending.command(command, else: own))
            }
            let change = command.pick(
                setup: arguments.setup,
                teardown: arguments.teardown,
                fullSetup: arguments.fullSetup
            )
            let text = Self.applied(change, to: current)
            guard text != current else { continue }
            // Back to the user's own text the command no longer waits; any other text is the agent's.
            after.pendingCommands =
                text == own
                ? after.pendingCommands?.without([command])
                : .waiting(command, as: text, removing: own, by: .agent(caller.agent), besides: after.pendingCommands)
        }
        // Without the project file a repository's copy list is an agent's copy-list file's: `copyPaths` waits
        // behind it.
        let listFile = caller.project.workspaceSettings().copyListFile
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
        let removes =
            after.pendingCommands.map { pending in
                PendingWorkspaceCommands.Command.allCases.contains(where: pending.removes)
            } == true
        let newText = after.pendingCommands?.hasNewText == true
        let note =
            listFile.map { Self.savedBeside(copyListFile: $0, removes: removes, newText: newText) }
            ?? Self.savedOnThisMac(waits: !marked.isEmpty, removes: removes, newText: newText)
        return Saved(undo: .preferences(previous: previous, written: written), note: note, waiting: marked)
    }

    /// Changes `.drakkar/workspace/workspace.json`, only while it holds the bytes of `file`.
    ///
    /// Each changed command is named as the agent's in the preferences until the user allows them, and so is each
    /// line in `waiting` that was not already the user's own, or is widened. The lines `waiting` asks to be shared wait
    /// in the preferences: the shared lines live in Drakkar whatever the machine's own list does.
    ///
    /// A command the agent removes stays in the file, running, until Allow takes it out: it only waits, and
    /// with nothing else to write the file is not rewritten. Sent back with the file's text, it no longer waits.
    private func saveToFile(
        _ arguments: WorkspaceSettingsArguments,
        waiting: Waiting,
        file: ReadFile,
        app: AppStore,
        for caller: Caller
    ) async throws -> Saved {
        let widened = waiting.widened
        let asked = waiting.shared.asked
        let waiting = waiting.rows
        let config = file.config
        let bytes = file.bytes
        let known = app.preferences(for: caller.root).pendingCommands
        // A command the file already has, newline aside, stays as written: its approval still holds.
        let changes = PendingWorkspaceCommands.Command.allCases.reduce(
            into: [PendingWorkspaceCommands.Command: WorkspaceConfigChange<String>]()
        ) { changes, command in
            changes[command] = Self.change(
                command.pick(setup: arguments.setup, teardown: arguments.teardown, fullSetup: arguments.fullSetup),
                of: command.pick(setup: config.setup, teardown: config.teardown, fullSetup: config.fullSetup)
            )
        }
        let written = { (command: PendingWorkspaceCommands.Command) -> WorkspaceConfigChange<String> in
            let change = changes[command] ?? .unchanged
            return change == .clear ? .unchanged : change
        }
        let setup = written(.setup)
        let teardown = written(.teardown)
        let fullSetup = written(.fullSetup)
        let removed = Set(PendingWorkspaceCommands.Command.allCases.filter { changes[$0] == .clear })
        let restored = Set(
            PendingWorkspaceCommands.Command.allCases.filter { command in
                let sent = command.pick(
                    setup: arguments.setup,
                    teardown: arguments.teardown,
                    fullSetup: arguments.fullSetup
                )
                guard case .set = sent else { return false }
                return changes[command] == .unchanged && known?.removes(command) == true
            }
        )
        let text = { (command: PendingWorkspaceCommands.Command) in
            WorkspaceConfig.normalizedCommand(
                command.pick(setup: config.setup, teardown: config.teardown, fullSetup: config.fullSetup)
            )
        }
        let newRemovals = removed.filter { known?.removes($0) != true || known?.removedText(of: $0) != text($0) }
        var copy = WorkspaceConfigChange<[String]>.unchanged
        var sync = WorkspaceConfigChange<[String]>.unchanged
        var presets = WorkspaceConfigChange<[String]>.unchanged
        // The lines before and after, for the marks of those waiting for Allow.
        var lists: (old: WorkspaceCopyList, new: WorkspaceCopyList)?
        if case .set(let copied) = arguments.copy {
            let old = WorkspaceCopyList(
                stored: config.copy ?? [],
                sync: config.sync,
                removedPresets: config.removedPresets,
                agents: caller.project.services.agents
            )
            let list = old.replacingLines(copied: copied, synced: arguments.synced)
            lists = (old, list)
            if list.copied != config.copy { copy = .set(list.copied) }
            if list.synced != config.sync { sync = .set(list.synced) }
            if list.removedPresets != (config.removedPresets ?? []) {
                presets = list.removedPresets.isEmpty ? .clear : .set(list.removedPresets)
            }
        }
        let rewritesFile =
            setup != .unchanged || teardown != .unchanged || fullSetup != .unchanged || copy != .unchanged
            || sync != .unchanged || presets != .unchanged
        guard rewritesFile || !newRemovals.isEmpty || !restored.isEmpty || !asked.isEmpty else {
            let marks = app.preferences(for: caller.root).pendingLines
            return Saved(undo: nil, note: Self.unchanged, waiting: waiting.filter { marks.contains($0.path) })
        }
        // Rewriting would change the file's format even with nothing to change in it.
        let writtenBytes =
            rewritesFile
            ? try await caller.project.writeWorkspaceConfig(
                .replace(
                    WorkspaceConfigEdit(
                        setup: setup,
                        teardown: teardown,
                        fullSetup: fullSetup,
                        copy: copy,
                        sync: sync,
                        removedPresets: presets
                    ),
                    expecting: bytes
                )
            ) ?? Data() : bytes
        // Read after the await: the preferences may have changed meanwhile.
        let kept = app.preferences(for: caller.root)
        let shared = Self.asking(asked, besides: kept.pendingSharedList, shared: kept.sharedCopyList)
        let pendingBefore = kept.pendingCommands
        var pendingWritten = pendingBefore
        let pendingLinesWritten =
            lists.map { Self.marks(kept.pendingLines, old: $0.old, saved: $0.new, waiting: waiting, widened: widened) }
            ?? kept.pendingLines
        for command in PendingWorkspaceCommands.Command.allCases {
            if restored.contains(command) {
                pendingWritten = pendingWritten?.without([command])
                continue
            }
            let change = changes[command] ?? .unchanged
            guard change != .unchanged else { continue }
            pendingWritten = .waiting(
                command,
                as: Self.applied(change, to: text(command)),
                removing: text(command),
                by: .agent(caller.agent),
                besides: pendingWritten
            )
        }
        caller.project.updatePreferences { entry in
            entry.pendingCommands = pendingWritten
            entry.pendingLines = pendingLinesWritten
            entry.pendingSharedList = shared
            entry.workspaceSetupAnswered = true
        }
        let marked = waiting.filter { pendingLinesWritten.contains($0.path) }
        return Saved(
            undo: .file(
                previous: bytes,
                written: writtenBytes,
                pendingBefore: pendingBefore,
                pendingWritten: pendingWritten,
                pendingLinesBefore: kept.pendingLines,
                pendingLinesWritten: pendingLinesWritten,
                sharedBefore: kept.pendingSharedList,
                sharedWritten: shared
            ),
            // Only lines asked to be shared: the file is as it was, and the answer says what waits.
            note: rewritesFile || !newRemovals.isEmpty || !restored.isEmpty
                ? Self.savedToFile(
                    waits: !marked.isEmpty,
                    removes: !removed.isEmpty,
                    newText: pendingWritten?.hasNewText == true
                ) : "",
            waiting: marked
        )
    }

    /// The lines `rows` the agent asks every machine to keep the same, sorted: those that wait, joined to the ones
    /// waiting before, and those shared already; why nothing is saved when the project is on one machine, or a line
    /// names more than one path or what each machine keeps its own. `.drakkar/workspace/` is left out.
    private func sharedAsk(_ rows: [CopyRow], app: AppStore, for caller: Caller) -> Result<SharedAsk, Refusal> {
        var ask = SharedAsk()
        let rows = rows.filter { !WorkspaceConfig.namesDrakkarFolder($0.path) }
        guard !rows.isEmpty else { return .success(ask) }
        guard app.sharedFiles.machines(holding: caller.project).count > 1 else {
            return .failure(Refusal(message: WorkspaceSettingsWords.sharedOnOneMachine(caller.project.project.name)))
        }
        let agents = caller.project.services.agents
        for row in rows {
            guard WorkspaceCopyList.namesOnePath(row.path) else {
                return .failure(Refusal(message: WorkspaceSettingsWords.sharedNotOnePath(row.path)))
            }
            if let own = agents.machineOwn(row.path) {
                return .failure(Refusal(message: WorkspaceSettingsWords.sharedMachineOwn(row.path, own)))
            }
        }
        let shared = caller.project.workspaceSettings().shared
        ask.already = rows.filter { shared.contains($0.path) }.map(\.path)
        ask.asked = rows.filter { !shared.contains($0.path) }
        return .success(ask)
    }

    /// The lines that wait for Allow once `asked` joins those waiting, `waiting`, read when the save writes them:
    /// a line asked for again in the other mode waits in the mode asked last, and one shared by then waits no more.
    /// `waiting` as it is when nothing is asked.
    private static func asking(_ asked: [CopyRow], besides waiting: SharedCopyList?, shared: SharedCopyList?)
        -> SharedCopyList?
    {
        guard !asked.isEmpty else { return waiting }
        let paths = Set(asked.map { WorkspaceCopyList.normalizedPath($0.path) })
        let kept = (waiting?.rows ?? []).filter { !paths.contains(WorkspaceCopyList.normalizedPath($0.path)) }
        let rows = (kept + asked).filter { !(shared ?? SharedCopyList()).contains($0.path) }
        return rows.isEmpty ? nil : SharedCopyList(rows: rows)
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
            copy: folder.workspaceSettings().copy,
            sync: folder.workspaceSettings().sync,
            removedPresets: folder.workspaceSettings().removedPresets,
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
    private func notify(_ change: UUID, app: AppStore, for caller: Caller) {
        guard caller.project.workspaceSettingsOpenCount == 0,
            case .project(let window)? = app.noticeWindow(for: caller.place)
        else { return }
        // The workspace (its branch's name), not the tab: a tab may be titled "workspace setup".
        let workspace = caller.place.workspace(of: caller.tab)
        let name = workspace.isMain ? caller.place.mainName : workspace.name
        let project = caller.project.project.name
        app.showWorkspaceNotice(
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

    /// Sorts the agent's synced lines `paths` by what the main checkout's git says of each: ignored, seen
    /// and untracked (waits for Allow), tracked, missing, or not to be synced at all.
    ///
    /// In a folder without git every line naming one path counts as ignored, as in
    /// ``ProjectStore/copyListFacts(for:copied:)``.
    private static func sorted(_ paths: [String], app: AppStore, for caller: Caller) async -> SyncedLines {
        let files = caller.project.services.workspaceFiles
        let single = paths.filter(WorkspaceCopyList.namesOnePath)
        let ignored = caller.project.isPlainRoot ? Set(single) : await files.ignoredPaths(single, in: caller.root)
        let seen = single.filter { !ignored.contains($0) }
        let visible = seen.isEmpty ? [] : await files.visibleToGit(seen, in: caller.root)
        let others = seen.filter { !visible.contains($0) }
        // A machine that cannot be asked finds nothing, so nothing counts as missing.
        let found =
            others.isEmpty
            ? [:] : (try? await caller.project.services.workspaceSettings.copyMatches(others, in: caller.root)) ?? [:]
        let missing = Set(others.filter { found[$0] == .notFound })
        let present = others.filter { !missing.contains($0) }
        let tracked = present.isEmpty ? [] : await files.trackedPaths(present, in: caller.root)
        var lines = SyncedLines()
        for path in paths {
            if ignored.contains(path) {
                lines.saved.append(path)
            } else if visible.contains(path) {
                lines.saved.append(path)
                lines.waiting.append(path)
            } else {
                let reason = notSyncedReason(
                    path,
                    missing: missing.contains(path),
                    tracked: tracked?.contains(path) == true
                )
                lines.refused.append((path, reason))
            }
        }
        return lines
    }

    /// Returns the files git sees of each of the agent's copied lines `lines` in the main checkout
    /// (``WorkspaceFileTools/visibleCopyPaths(_:in:)``); none in a folder without git, which has none.
    ///
    /// When git cannot tell, every line waits with no files named: copying checks again what git sees, so
    /// a line that brings none holds nothing back, while one that does stays out until Allow.
    private static func visibleFiles(of lines: [String], app: AppStore, for caller: Caller) async
        -> [String: [String]]
    {
        guard !lines.isEmpty, caller.project.repository.isGit else { return [:] }
        guard let visible = await caller.project.services.workspaceFiles.visibleCopyPaths(lines, in: caller.root) else {
            return Dictionary(lines.filter { !$0.isEmpty && !$0.hasPrefix("!") }.map { ($0, []) }) { first, _ in first }
        }
        return visible
    }

    /// The lines marked as waiting for Allow after an agent's save.
    ///
    /// Those marked before that are still lines in the same mode, and those in `waiting`, except a line
    /// there before in that mode without a mark, the user's own, unless the save widened what git sees of it.
    ///
    /// - Parameters:
    ///   - marked: ``ProjectPreferences/pendingLines`` before the save.
    ///   - old: The copy list before the save.
    ///   - saved: The copy list the save leaves.
    ///   - waiting: The agent's lines git sees files of: synced ones normalized, copied ones as written.
    ///   - widened: The copied lines of `waiting` git sees more files of than before the save.
    /// - Returns: The marks, in the order of `saved`'s lines.
    private static func marks(
        _ marked: [String],
        old: WorkspaceCopyList,
        saved: WorkspaceCopyList,
        waiting: [CopyRow],
        widened: Set<String>
    ) -> [String] {
        let kept = Set(old.rows(marked: marked))
        let own = Set(old.rows).subtracting(kept).filter { $0.mode == .sync || !widened.contains($0.path) }
        let waiting = Set(waiting).subtracting(own)
        return saved.rows.filter { kept.contains($0) || waiting.contains($0) }.map(\.path)
    }

    /// Why the synced line `path` was not saved: `missing` when the main checkout lacks it, `tracked` when
    /// git tracks it; neither when git could not tell.
    private static func notSyncedReason(_ path: String, missing: Bool, tracked: Bool) -> String {
        guard WorkspaceCopyList.namesOnePath(path) else {
            return "Only one path can be synced, not a pattern; send it as a string to copy it."
        }
        guard !missing else {
            return "\(path) is not in the project yet; sync it once it exists, or send it as a string to copy it."
        }
        guard !tracked else { return "Git tracks \(path), so it can't be synced; send it as a string to copy it." }
        return "Add \(path) to .gitignore to sync it."
    }

    /// One line of the answer's `waiting`: the line, and for a copied one its mode and the files git sees.
    private static func waitingEntry(_ row: CopyRow, files: [String]) -> JSONValue {
        switch row.mode {
        case .sync:
            return .object(["path": .string(row.path), "reason": .string(waitingReason(sync: row.path))])
        case .copy:
            return .object([
                "path": .string(row.path),
                "mode": .string(row.mode.rawValue),
                "files": .array(files.map(JSONValue.string)),
                "reason": .string(waitingReason(copyFiles: files)),
            ])
        }
    }

    /// One line of the answer's `waiting` the agent asked every machine to keep the same.
    private static func sharedWaitingEntry(_ row: CopyRow) -> JSONValue {
        .object([
            "path": .string(row.path),
            "mode": .string(row.mode.rawValue),
            "shared": .bool(true),
            "reason": .string(WorkspaceSettingsWords.sharedWaitingReason),
        ])
    }

    /// What happens to the synced line `path` the user has yet to allow.
    private static func waitingReason(sync path: String) -> String {
        "Waits for the user's Allow in Workspace settings: then \(path) goes to .git/info/exclude on this Mac and "
            + "syncs."
    }

    /// What happens to the files `files` git sees of a copied line the user has yet to allow.
    static func waitingReason(copyFiles files: [String]) -> String {
        WorkspaceSettingsWords.waitingReason(copyFiles: files, on: "this Mac")
    }

    /// The command `change` leaves of `current`, both normalized.
    private static func applied(_ change: WorkspaceConfigChange<String>, to current: String?) -> String? {
        switch change {
        case .unchanged: current
        case .set(let command): command
        case .clear: nil
        }
    }

    /// `change` of a command the file holds as `current`; `.unchanged` when it would keep its text.
    private static func change(_ change: WorkspaceConfigChange<String>, of current: String?)
        -> WorkspaceConfigChange<String>
    {
        applied(change, to: WorkspaceConfig.normalizedCommand(current)) == WorkspaceConfig.normalizedCommand(current)
            ? .unchanged : change
    }

    /// The answer of a save on this Mac; `waits` when entries of the copy list wait for the user's Allow.
    private static func savedOnThisMac(waits: Bool, removes: Bool, newText: Bool) -> String {
        "Saved on this Mac. \(appliesNow(waits: waits))" + (removes ? " \(removedNote(newText: newText))" : "")
    }
    private static func savedBeside(copyListFile file: String, removes: Bool, newText: Bool) -> String {
        "Saved on this Mac. The copy list is read from \(file); edit that file to change it. The commands wait for "
            + "the user's Allow." + (removes ? " \(removedNote(newText: newText))" : "")
    }
    /// The answer of a save to the project's file; `waits` when entries of the copy list wait for the user's
    /// Allow, `removes` when a command the file holds waits to go.
    private static func savedToFile(waits: Bool, removes: Bool, newText: Bool) -> String {
        "Saved to \(WorkspaceConfig.relativePath). \(appliesNow(waits: waits))"
            + (removes
                ? " \(removedNote(newText: newText)) A removed command stays in the file until then, so there is nothing to "
                    + "commit for it yet."
                : "")
    }
    /// What a removal means until Allow: beside a new text nothing runs, as the commands are allowed as one set.
    static func removedNote(newText: Bool) -> String {
        WorkspaceSettingsWords.removedNote(newText: newText)
    }
    private static func appliesNow(waits: Bool) -> String {
        waits
            ? "The copy list applies now, but for its entries in waiting; those and the commands wait for the user's "
                + "Allow."
            : "The copy list applies now; the commands wait for the user's Allow."
    }
    private static let unchanged = "Nothing changed."
    private static let carriedOnThisMac =
        ".drakkar/workspace/ is kept out of git and copied into workspaces and agent copies by Drakkar."

    /// What Drakkar does with `.drakkar/workspace/` beside the project's file, for the agent; `nil` when there is
    /// nothing to say: no scripts going to git with the file, or git could not tell.
    private static func fileFolderNote(_ folder: DrakkarFolderFiles, sharing: WorkspaceFileSharing) -> String? {
        switch (folder.isTracked, sharing) {
        case (true, _):
            return ".drakkar/workspace/ is in git: new or changed scripts there are changes to commit with the code."
        case (false, .keptLocal):
            return
                ".drakkar/workspace/ is kept out of git (Kept local); Drakkar copies it into workspaces and agent copies."
        case (false, .committed) where !folder.scripts.isEmpty:
            return
                "The commands use the scripts in .drakkar/workspace/ (\(folder.scripts.joined(separator: ", "))); they go "
                + "to git with workspace.json (Committed). Do not commit them unless the user asks."
        default:
            return nil
        }
    }

    private static func text(of error: any Error) -> String {
        let file = WorkspaceConfig.relativePath
        switch error {
        case WorkspaceFilesError.changedMeanwhile:
            return "\(file) changed meanwhile, so nothing was saved; call save_workspace_settings again."
        case WorkspaceFilesError.readFailed(_, let reason):
            return "\(file) cannot be read, so nothing was saved: \(reason)"
        case WorkspaceFilesError.writeFailed(_, let reason):
            return "Could not write \(file): \(reason)"
        default:
            return "Could not save the workspace settings: \(error.localizedDescription)"
        }
    }
}
