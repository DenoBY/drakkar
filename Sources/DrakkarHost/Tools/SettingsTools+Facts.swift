import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// What `workspace_settings` reads of a project on the machine's own disk: which lines of the copy list git ignores or
// sees, what of `.drakkar/workspace/` Drakkar brings, and whether the project's file is Kept local.
extension SettingsTools {
    /// Where Drakkar's own settings of the project are kept, in the tools' words: on the user's Mac, this one or not.
    private static func ownSettings(of machine: AutomationToolMachine) -> String {
        machine == .server ? "The user's Mac" : "This Mac"
    }

    /// Where the copy list of Drakkar's own settings is read from, in the tools' words.
    private static func ownListPlace(of machine: AutomationToolMachine) -> String {
        machine == .server ? "the user's Mac" : "this Mac"
    }

    /// The project at `root` with its settings and preferences, for the settings tools.
    struct SettingsProject: Sendable {
        let root: URL
        let name: String
        let preferences: ProjectPreferences
        /// True for a folder of several repositories that is no repository itself: no git sees its lines.
        let isPlain: Bool
    }

    /// `workspace_settings` of one project: where its settings are kept, its commands and whether they run, the copy
    /// list with what each line does, what Drakkar brings itself and what waits for the user's Allow.
    func settingsObject(of project: SettingsProject, on engine: isolated some SettingsToolsEngine) async -> [String:
        JSONValue]
    {
        let machine = engine.machine
        let settings = await engine.maker.settings(of: project.root, preferences: project.preferences)
        let inFile = if case .repository = settings.commandSource { true } else { false }
        let list = settings.copyList
        let marked = list.rows(marked: project.preferences.pendingLines)
        let pendingCopy = marked.filter { $0.mode == .copy }.map(\.path)
        let lines = await copyListFacts(
            of: project,
            sync: settings.sync,
            copied: pendingCopy.isEmpty ? [] : settings.copy,
            marked: marked,
            on: engine
        )
        let folder = await drakkarFolder(in: project.root, on: engine)
        let sharing = await fileSharing(of: project.root, on: engine)
        var object: [String: JSONValue] = [
            "stored_in": .string(
                WorkspaceSettingsWords.storedIn(
                    inFile: inFile,
                    sharing: sharing,
                    ownSettings: Self.ownSettings(of: machine)
                )
            ),
            "setup": settings.setup.map(JSONValue.string) ?? .null,
            "full_setup": settings.fullSetup.map(JSONValue.string) ?? .null,
            "teardown": settings.teardown.map(JSONValue.string) ?? .null,
            "copy": .array(
                list.rows.map {
                    WorkspaceSettingsWords.copyEntry(
                        of: $0,
                        lines: lines,
                        machine: machine.name,
                        shared: settings.shared.contains($0.path)
                    )
                }
            ),
            "copy_read_from": .string(
                inFile ? WorkspaceConfig.relativePath : settings.copyListFile ?? Self.ownListPlace(of: machine)
            ),
            "presets": .array(WorkspaceSettingsWords.presets(of: list)),
            "brought_by_drakkar": .array(
                WorkspaceSettingsWords.brought(folder: folder, inFile: inFile, sharing: sharing)
            ),
            "commands": .string(
                WorkspaceSettingsWords.Commands(settings: settings, preferences: project.preferences).text
            ),
        ]
        let waiting = WorkspaceSettingsWords.waitingForAllow(
            sync: settings.sync.filter { lines.awaitsAllow($0) },
            copy: settings.copy.filter { lines.awaitsAllow(copyLine: $0) },
            shared: settings.pendingShared,
            commands: settings.awaiting,
            inFile: inFile
        )
        if let waiting { object["waiting_for_allow"] = .object(waiting) }
        return object
    }

    /// Which of `sync`, the synced lines, may be synced, which presets the main checkout has and git ignores, which of
    /// both git sees, and which files git sees of each of `copied`, as the window reads them of its projects.
    ///
    /// - Parameters:
    ///   - project: The project, on this machine's disk.
    ///   - sync: The synced lines.
    ///   - copied: The copied lines whose files git sees are asked of.
    ///   - marked: The lines an agent saved while git saw them: those git still sees wait for the user's Allow.
    ///   - engine: The engine that answers.
    /// - Returns: The facts; when git cannot tell, no line may be synced and none is visible to git.
    func copyListFacts(
        of project: SettingsProject,
        sync: [String],
        copied: [String],
        marked: [CopyRow],
        on engine: isolated some SettingsToolsEngine
    ) async -> CopyListFacts {
        let root = project.root
        let lines = sync.filter(WorkspaceCopyList.namesOnePath)
        let deleter = engine.deleter
        let allPresets = deleter.agents.presets
        let presets = allPresets.map(\.path)
        let asked = lines.map(WorkspaceCopyList.normalizedPath) + presets
        let plain = project.isPlain
        let list = engine.maker.copier.list
        let log = engine.log
        let ignored = plain ? Set(asked) : await list.ignoredPaths(asked, in: root, log: log)
        let visible = plain ? [] : await deleter.settings.visibleToGit(asked, in: root)
        let copyVisible =
            plain || copied.isEmpty ? [:] : await list.visibleCopyPaths(copied, in: root, log: log) ?? [:]
        let found = await deleter.settings.copyMatches(presets, in: root)
        let pendingSync = marked.filter { $0.mode == .sync }.map(\.path)
        let pendingCopy = marked.filter { $0.mode == .copy }.map(\.path)
        return CopyListFacts(
            syncable: Set(lines.filter { ignored.contains(WorkspaceCopyList.normalizedPath($0)) }),
            presets: allPresets.map { preset in
                PresetFacts(
                    preset: preset,
                    exists: found[preset.path].map { $0 != .notFound } ?? false,
                    isIgnored: ignored.contains(preset.path)
                )
            },
            visibleToGit: visible,
            copyVisibleToGit: copyVisible,
            awaitingAllow: visible.intersection(pendingSync),
            copyAwaitingAllow: Set(pendingCopy.filter { copyVisible[$0] != nil })
        )
    }

    /// What the project's `.drakkar/workspace/` holds, and whether git tracks any of it.
    func drakkarFolder(in root: URL, on engine: isolated some SettingsToolsEngine) async -> DrakkarFolderFiles {
        let files = await engine.deleter.settings.drakkarFolderFiles(in: root)
        let git = engine.deleter.git
        return await DrakkarFolderFiles.read(files: files) {
            try await git.trackedFiles(under: [DrakkarFolder.workspacePath], in: root)
        }
    }

    /// Whether `.drakkar/workspace/` of the project at `root` is kept out of git: Kept local.
    func fileSharing(of root: URL, on engine: isolated some SettingsToolsEngine) async -> WorkspaceFileSharing {
        let deleter = engine.deleter
        guard let exclude = try? await deleter.git.gitPath("info/exclude", in: root) else { return .committed }
        return await deleter.settings.excludedDrakkarFolder(excludeFile: exclude).isExcluded ? .keptLocal : .committed
    }
}
