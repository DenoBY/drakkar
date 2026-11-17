import DrakkarModel
import DrakkarServices
import Foundation

extension WorkspaceSettingsToolBroker {
    /// `workspace_settings`: the project's settings as Drakkar applies them and the last setup, full setup
    /// and teardown run of each workspace; nothing changes.
    func readSettings(app: AppStore, for caller: Caller) async -> MCPToolResult {
        let project = caller.project
        var settings = await settingsFacts(of: project, app: app)
        let machines = app.sharedFiles.machines(holding: project)
        if machines.count > 1 {
            settings["machines"] = .array(machines.map { .string($0.name) })
            settings["machines_note"] = .string(WorkspaceSettingsWords.machinesNote)
        }
        var json: [String: JSONValue] = [
            "settings": .object(settings),
            "workspaces": .array(
                project.workspaces.map { workspace in .object(lastRuns(of: workspace, in: project)) }
            ),
        ]
        if let removed = project.services.workspaceRuns.lastRemoved(in: PathKey.normalized(caller.root)) {
            var object = Self.facts(of: removed.run)
            object["workspace"] = .string(removed.workspace)
            json["last_teardown_of_a_deleted_workspace"] = .object(object)
        }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(json)))
    }

    /// `workspace_settings` in a folder of several repositories without `project`: the folder's own settings
    /// when it has no git, and each project's place in the folder, ports, setup, commands and the last setup
    /// of its worktree in each workspace; nothing changes.
    func readFolderSummary(app: AppStore, for caller: Caller) async -> MCPToolResult {
        let folder = caller.place
        var json: [String: JSONValue] = [:]
        if !folder.repository.isGit {
            var own = await settingsFacts(of: folder, app: app)
            own["name"] = .string(folder.project.name)
            json["folder"] = .object(own)
        }
        var projects: [JSONValue] = []
        for (place, root) in folder.repository.projects.enumerated() {
            var object: [String: JSONValue] = [
                "project": .string(root.name),
                "place": .number(Double(place)),
                "ports": .string(Self.portsLine(place: place)),
            ]
            guard let store = root.isRoot ? folder : folder.projectStore(at: root.path) else {
                object["note"] = "Drakkar is still reading this project"
                projects.append(.object(object))
                continue
            }
            let sync = await store.syncAwaitingAllow()
            let copy = await store.copyAwaitingAllow().map(\.line)
            // Read after the awaits: the settings are those of now.
            let settings = store.workspaceSettings()
            object["setup"] = settings.setup.map(JSONValue.string) ?? .null
            object["commands"] = .string(Self.commandsState(of: settings))
            if let waiting = Self.waitingForAllow(of: settings, sync: sync, copy: copy) {
                object["waiting_for_allow"] = .object(waiting)
            }
            if root.isRoot { object["note"] = .string(WorkspaceSettingsWords.folderItselfNote) }
            object["workspaces"] = .array(memberRuns(of: root.path, store: store, in: folder))
            projects.append(.object(object))
        }
        json["projects"] = .array(projects)
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(json)))
    }

    /// Where the ports of the project at `place` in its folder lie in a workspace of several repositories.
    static func portsLine(place: Int) -> String {
        WorkspaceSettingsWords.portsLine(place: place)
    }

    /// The last setup of the worktree of the project at `root` in each workspace of the folder `folder` that
    /// holds it, by the workspace's name.
    private func memberRuns(of root: URL, store: ProjectStore, in folder: ProjectStore) -> [JSONValue] {
        folder.workspaceGroups.compactMap { group -> JSONValue? in
            guard let member = group.member(of: root) else { return nil }
            let folderKey = PathKey.normalized(group.folder)
            let name = folder.workspaces.first { PathKey.normalized($0.path) == folderKey }.map(folder.toolName(of:))
            let runs = store.services.workspaceRuns.lastRuns(in: PathKey.normalized(member.worktree))
            var object: [String: JSONValue] = [
                "workspace": .string(name ?? group.name),
                "setup": runs?.setup.map { .object(Self.facts(ofSetup: $0)) } ?? "no run recorded",
            ]
            if store.runsCommand(at: member.worktree) { object["now"] = "a setup or teardown is running" }
            return .object(object)
        }
    }

    /// Where the settings are kept, the commands and whether they run, the copy list with its modes, what
    /// Drakkar brings itself, and what waits for the user's Allow.
    private func settingsFacts(of project: ProjectStore, app: AppStore) async -> [String: JSONValue] {
        let folder = await project.drakkarFolder()
        let sharing = await project.workspaceFileSharing()
        var settings = project.workspaceSettings()
        // The files git sees of the copied lines matter only for those that may wait.
        var asked = (sync: settings.sync, copy: settings.pendingCopy.isEmpty ? [] : settings.copy)
        var lines = await project.copyListFacts(for: asked.sync, copied: asked.copy)
        // Re-read after the await: the settings may have changed meanwhile, and the facts must be of their lines.
        settings = project.workspaceSettings()
        while settings.sync != asked.sync || (!settings.pendingCopy.isEmpty && settings.copy != asked.copy) {
            asked = (settings.sync, settings.pendingCopy.isEmpty ? [] : settings.copy)
            lines = await project.copyListFacts(for: asked.sync, copied: asked.copy)
            settings = project.workspaceSettings()
        }
        return Self.facts(of: settings, folder: folder, sharing: sharing, lines: lines)
            .merging(["commands": .string(Self.commandsState(of: settings))]) { $1 }
    }

    /// What one workspace's last setup, full setup and teardown came to, as the log keeps them.
    private func lastRuns(of workspace: WorkspaceModel, in project: ProjectStore) -> [String: JSONValue] {
        let runs = project.services.workspaceRuns.lastRuns(in: PathKey.normalized(workspace.path))
        var object: [String: JSONValue] = [
            "workspace": .string(project.toolName(of: workspace)),
            "setup": runs?.setup.map { .object(Self.facts(ofSetup: $0)) } ?? "no run recorded",
        ]
        if let full = runs?.fullSetup { object["full_setup"] = .object(Self.facts(ofSetup: full)) }
        if let teardown = runs?.teardown { object["teardown"] = .object(Self.facts(of: teardown)) }
        if project.runsFullSetup(at: workspace.path) {
            object["now"] = "the full setup is running"
        } else if project.runsCommand(at: workspace.path) {
            object["now"] = "a setup or teardown is running"
        }
        return object
    }

    /// One setup run for the agent, as ``facts(of:)`` gives it; a stopped setup says who stopped it.
    static func facts(ofSetup run: WorkspaceCommandRun) -> [String: JSONValue] {
        WorkspaceSettingsWords.setupRun(run)
    }

    /// One run for the agent: command, outcome, exit status, start, duration and the end of the output.
    static func facts(of run: WorkspaceCommandRun) -> [String: JSONValue] {
        WorkspaceSettingsWords.run(run)
    }

    /// Where the settings are kept, the commands, the copy list with its modes and what Drakkar brings itself.
    private static func facts(
        of settings: WorkspaceSettingsSnapshot,
        folder: DrakkarFolderFiles,
        sharing: WorkspaceFileSharing,
        lines: CopyListFacts
    ) -> [String: JSONValue] {
        let inFile = settings.source == .repoFile
        let list = settings.copyList
        var object: [String: JSONValue] = [
            "stored_in": .string(
                WorkspaceSettingsWords.storedIn(inFile: inFile, sharing: sharing, ownSettings: "This Mac")
            ),
            "setup": settings.setup.map(JSONValue.string) ?? .null,
            "full_setup": settings.fullSetup.map(JSONValue.string) ?? .null,
            "teardown": settings.teardown.map(JSONValue.string) ?? .null,
            "copy": .array(
                list.rows.map {
                    WorkspaceSettingsWords.copyEntry(
                        of: $0,
                        lines: lines,
                        machine: "this Mac",
                        shared: settings.shared.contains($0.path)
                    )
                }
            ),
            "copy_read_from": .string(
                inFile
                    ? WorkspaceConfig.relativePath
                    : settings.copyListFile ?? "this Mac"
            ),
            "presets": .array(presets(of: list)),
            "brought_by_drakkar": .array(
                WorkspaceSettingsWords.brought(folder: folder, inFile: inFile, sharing: sharing)
            ),
        ]
        let sync = settings.sync.filter { lines.awaitsAllow($0) }
        let copy = settings.copy.filter { lines.awaitsAllow(copyLine: $0) }
        if let waiting = waitingForAllow(of: settings, sync: sync, copy: copy) {
            object["waiting_for_allow"] = .object(waiting)
        }
        return object
    }

    /// The commands waiting for the user's Allow and who saved them, those that wait to go named apart, and
    /// the synced lines `sync` and copied lines `copy` that wait, `nil` when nothing waits.
    private static func waitingForAllow(
        of settings: WorkspaceSettingsSnapshot,
        sync: [String],
        copy: [String]
    ) -> [String: JSONValue]? {
        WorkspaceSettingsWords.waitingForAllow(
            sync: sync,
            copy: copy,
            shared: settings.pendingShared,
            commands: settings.pending,
            inFile: settings.source == .repoFile
        )
    }

    /// The presets synced without an entry, and those the user removed; a listed one is in "copy".
    private static func presets(of list: WorkspaceCopyList) -> [JSONValue] {
        WorkspaceSettingsWords.presets(of: list)
    }

    /// Whether the commands run, for the agent; a refusal says it after "the commands are".
    static func commandsState(of settings: WorkspaceSettingsSnapshot) -> String {
        commands(of: settings).text
    }

    /// Whether the commands run, as the tools' words name it.
    static func commands(of settings: WorkspaceSettingsSnapshot) -> WorkspaceSettingsWords.Commands {
        WorkspaceSettingsWords.Commands(
            hasCommands: settings.setup != nil || settings.fullSetup != nil || settings.teardown != nil,
            isTheUsers: settings.approvable == nil,
            waitsForNewText: settings.waitsForNewText,
            isSkipped: settings.isSkipped,
            isApproved: settings.isApproved,
            changedScripts: settings.changedScripts
        )
    }
}
