import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// What `workspace_settings` reads of a project on the machine's own disk: which lines of the copy list git ignores or
// sees, what of `.drakkar/workspace/` Drakkar brings, and whether the project's file is Kept local.
extension HostEngine {
    /// The project's machine as its agent knows it, in the tools' words.
    var toolMachine: String { startsAgents ? "this server" : "this Mac" }
    /// Where Drakkar's own settings of the project are kept, in the tools' words: on the user's Mac, this one or not.
    var ownSettings: String { startsAgents ? "The user's Mac" : "This Mac" }
    /// Where the copy list of Drakkar's own settings is read from, in the tools' words.
    var ownListPlace: String { startsAgents ? "the user's Mac" : "this Mac" }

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
    func settingsObject(of project: SettingsProject) async -> [String: JSONValue] {
        let settings = await maker.settings(of: project.root, preferences: project.preferences)
        let inFile = if case .repository = settings.commandSource { true } else { false }
        let list = settings.copyList
        let marked = list.rows(marked: project.preferences.pendingLines)
        let pendingCopy = marked.filter { $0.mode == .copy }.map(\.path)
        let lines = await copyListFacts(
            of: project,
            sync: settings.sync,
            copied: pendingCopy.isEmpty ? [] : settings.copy,
            marked: marked
        )
        let folder = await drakkarFolder(in: project.root)
        let sharing = await fileSharing(of: project.root)
        var object: [String: JSONValue] = [
            "stored_in": .string(
                WorkspaceSettingsWords.storedIn(inFile: inFile, sharing: sharing, ownSettings: ownSettings)
            ),
            "setup": settings.setup.map(JSONValue.string) ?? .null,
            "full_setup": settings.fullSetup.map(JSONValue.string) ?? .null,
            "teardown": settings.teardown.map(JSONValue.string) ?? .null,
            "copy": .array(
                list.rows.map {
                    WorkspaceSettingsWords.copyEntry(
                        of: $0,
                        lines: lines,
                        machine: toolMachine,
                        shared: settings.shared.contains($0.path)
                    )
                }
            ),
            "copy_read_from": .string(inFile ? WorkspaceConfig.relativePath : settings.copyListFile ?? ownListPlace),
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
    /// - Returns: The facts; when git cannot tell, no line may be synced and none is visible to git.
    func copyListFacts(
        of project: SettingsProject,
        sync: [String],
        copied: [String],
        marked: [CopyRow]
    ) async -> CopyListFacts {
        let root = project.root
        let lines = sync.filter(WorkspaceCopyList.namesOnePath)
        let allPresets = deleter.agents.presets
        let presets = allPresets.map(\.path)
        let asked = lines.map(WorkspaceCopyList.normalizedPath) + presets
        let plain = project.isPlain
        let ignored = plain ? Set(asked) : await ignoredPaths(asked, in: root)
        let visible = plain ? [] : await deleter.settings.visibleToGit(asked, in: root)
        let copyVisible = plain || copied.isEmpty ? [:] : await visibleCopyPaths(copied, in: root) ?? [:]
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

    /// The paths of `paths` git ignores in `root`; none when git cannot tell.
    private func ignoredPaths(_ paths: [String], in root: URL) async -> Set<String> {
        let paths = Set(paths.filter { !$0.isEmpty })
        guard !paths.isEmpty else { return [] }
        do {
            return try await maker.copier.ignored(paths.sorted(), in: root)
        } catch {
            platform.log.error("Cannot tell which paths git ignores", detail: String(describing: error))
            return []
        }
    }

    /// The files git sees that each of the copied lines `lines` brings into new workspaces, by the line as written;
    /// `nil` when git cannot tell.
    private func visibleCopyPaths(_ lines: [String], in root: URL) async -> [String: [String]]? {
        let lines = lines.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return [:] }
        do {
            let copied = try await maker.copier.matchingUntracked(lines, in: root)
            guard !copied.isEmpty else { return [:] }
            return try await maker.copier.visibleUntracked(lines, among: copied, in: root)
        } catch {
            platform.log.error("Cannot tell what git sees of the copy list", detail: String(describing: error))
            return nil
        }
    }

    /// What the project's `.drakkar/workspace/` holds, and whether git tracks any of it.
    func drakkarFolder(in root: URL) async -> DrakkarFolderFiles {
        let files = await deleter.settings.drakkarFolderFiles(in: root)
        let git = deleter.git
        return await DrakkarFolderFiles.read(files: files) {
            try await git.trackedFiles(under: [DrakkarFolder.workspacePath], in: root)
        }
    }

    /// Whether `.drakkar/workspace/` of the project at `root` is kept out of git: Kept local.
    func fileSharing(of root: URL) async -> WorkspaceFileSharing {
        guard let exclude = try? await deleter.git.gitPath("info/exclude", in: root) else { return .committed }
        return await deleter.settings.excludedDrakkarFolder(excludeFile: exclude).isExcluded ? .keptLocal : .committed
    }
}
