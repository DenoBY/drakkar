import DrakkarModel
import DrakkarProtocol
import Foundation

extension WorkspaceSettingsState {
    /// Reads which of `paths`, lines of the copy list, may be synced, which presets the main checkout
    /// has and git ignores, which of both git sees, and which files git sees of each of `copied`, for the
    /// copy list of Workspace settings.
    ///
    /// In a folder of several repositories that is no repository itself, every line naming one path may be
    /// synced and every preset counts as ignored: a workspace takes them as its own copies, and no git sees them.
    ///
    /// - Parameters:
    ///   - paths: Lines of the copy list of both modes, as the list keeps them.
    ///   - copied: The copied lines of the list, in order: their files are found as a workspace's copy
    ///     finds them (``WorkspaceFileTools/visibleCopyPaths(_:in:)``).
    /// - Returns: The facts; when git cannot tell what it ignores, no line may be synced, no preset is
    ///   ignored and none is visible to git.
    package func copyListFacts(for paths: [String], copied: [String] = []) async -> CopyListFacts {
        let root = model.project.root
        let lines = paths.filter(WorkspaceCopyList.namesOnePath)
        let allPresets = services.agents.presets
        let presets = allPresets.map(\.path)
        let asked = lines.map(WorkspaceCopyList.normalizedPath) + presets
        let plain = isPlainRoot
        let files = services.workspaceFiles
        let settingsFiles = services.workspaceSettings
        async let askedIgnored = plain ? Set(asked) : files.ignoredPaths(asked, in: root)
        async let askedVisible = plain ? [] : files.visibleToGit(asked, in: root)
        async let copiedVisible = plain || copied.isEmpty ? [:] : files.visibleCopyPaths(copied, in: root) ?? [:]
        // A machine that cannot be asked finds nothing: the presets show no count.
        async let presetMatches = (try? settingsFiles.copyMatches(presets, in: root)) ?? [:]
        let (ignored, visible, copyVisible, found) = await (askedIgnored, askedVisible, copiedVisible, presetMatches)
        // Read after the awaits: the marks are those of the settings now.
        let settings = snapshot()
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
            awaitingAllow: visible.intersection(settings.pendingSync),
            copyAwaitingAllow: Set(settings.pendingCopy.filter { copyVisible[$0] != nil })
        )
    }

    /// Reads the synced lines an agent saved that still wait for the user's Allow: marked
    /// (``WorkspaceSettingsSnapshot/pendingSync``), and git still sees them.
    ///
    /// - Returns: The paths in the order of the copy list; none when git cannot tell.
    package func syncAwaitingAllow() async -> [String] {
        let marked = snapshot().pendingSync
        guard !marked.isEmpty, !isPlainRoot else { return [] }
        let visible = await services.workspaceFiles.visibleToGit(marked, in: root)
        // Re-read after await: the settings may have changed meanwhile.
        return snapshot().pendingSync.filter(visible.contains)
    }

    /// Reads the copied lines an agent saved that still wait for the user's Allow, with the files of each
    /// git sees: marked (``WorkspaceSettingsSnapshot/pendingCopy``), and git still sees any.
    ///
    /// - Returns: The lines in the order of the copy list; none when git cannot tell.
    package func copyAwaitingAllow() async -> [CopyLinePaths] {
        var settings = snapshot()
        guard !settings.pendingCopy.isEmpty, !isPlainRoot else { return [] }
        var copied = settings.copy
        var visible = await services.workspaceFiles.visibleCopyPaths(copied, in: root) ?? [:]
        // Re-read after await: each line's files depend on the whole list, which may have changed meanwhile.
        settings = snapshot()
        while settings.copy != copied {
            copied = settings.copy
            visible = await services.workspaceFiles.visibleCopyPaths(copied, in: root) ?? [:]
            settings = snapshot()
        }
        return settings.pendingCopy.compactMap { line in visible[line].map { CopyLinePaths(line: line, paths: $0) } }
    }

    /// Allow of a project's box: applies its commands waiting for Allow and keeps its lines that wait out
    /// of git on this Mac (``ignoreOnThisMac(_:)``, ``ignoreOnThisMac(copyLine:paths:)``), each exactly as
    /// the box showed them.
    ///
    /// A command the user edited and did not save yet is saved as theirs, the others are approved
    /// (``allowWorkspaceCommands(shown:edited:)``). A line that waits now but was not shown, such as one an
    /// agent saved since, stays waiting. A copied line hides the files the box named, not those found now:
    /// one that appeared since is the user's to see.
    ///
    /// - Parameters:
    ///   - commands: ``WorkspaceSettingsSnapshot/pending`` as the box showed it; `nil` when it showed none.
    ///   - edited: The text the box showed in place of each waiting command the user edited.
    ///   - sync: The paths the box showed as waiting (``syncAwaitingAllow()``).
    ///   - copy: The copied lines the box showed as waiting, with their files (``copyAwaitingAllow()``).
    /// - Returns: False when the commands changed since they were shown, nothing done then, or a path
    ///   could not be written to `info/exclude`, with a notice.
    @discardableResult
    package func allowWaitingSettings(
        commands: WorkspaceCommands?,
        edited: [PendingWorkspaceCommands.Command: String] = [:],
        sync: [String],
        copy: [CopyLinePaths] = []
    ) async -> Bool {
        if let commands {
            guard await allowWorkspaceCommands(shown: commands, edited: edited) else { return false }
        }
        var ignored = true
        if !sync.isEmpty {
            let waiting = Set(await syncAwaitingAllow())
            for path in sync.map(WorkspaceCopyList.normalizedPath) where waiting.contains(path) {
                if await !ignoreOnThisMac(path) { ignored = false }
            }
        }
        for shown in copy where snapshot().pendingCopy.contains(shown.line) {
            if await !ignoreOnThisMac(copyLine: shown.line, paths: shown.paths) { ignored = false }
        }
        return ignored
    }

    /// Ignore on this Mac: adds `/<path>` to the repository's `info/exclude`, so git ignores the synced
    /// root and new workspaces get it; nothing is committed and `.gitignore` stays as it is.
    ///
    /// Drakkar writes such a line only here, when the user asks: the file is shared by every worktree,
    /// so the line hides the path in the main checkout too. A path an agent saved no longer waits for Allow.
    ///
    /// - Parameter path: A synced root of the copy list, such as `CLAUDE.local.md`.
    /// - Returns: False, with a notice, when the file could not be written.
    @discardableResult
    package func ignoreOnThisMac(_ path: String) async -> Bool {
        let path = WorkspaceCopyList.normalizedPath(path)
        do {
            try await services.workspaceFiles.ignoreOnThisMac(path, in: root)
        } catch {
            delegate?.notice = .failure(title: "Not ignored", detail: Self.fileMessage(of: error))
            return false
        }
        if app?.preferencesApp.preferences(for: root).pendingLines.contains(path) == true {
            updatePreferences { $0.pendingLines.removeAll { $0 == path } }
        }
        revision += 1
        return true
    }

    /// Ignore on this Mac of a copied line: hides the files git sees of it.
    ///
    /// Adds `/<path>` for each of them to the repository's `info/exclude`, as ``ignoreOnThisMac(_:)`` does for a synced
    /// root. The line itself is not written: for `.env*` a tracked `.env.example` stays in git, and a file it finds
    /// later is seen again.
    ///
    /// The line, if an agent saved it, no longer waits for Allow once every path is written.
    ///
    /// - Parameters:
    ///   - line: The copied line, as the list keeps it.
    ///   - paths: Its files git sees as the list showed them (``CopyListFacts/visiblePaths(copyLine:)``).
    /// - Returns: False, with a notice, when a path could not be written; those before it stay written.
    @discardableResult
    package func ignoreOnThisMac(copyLine line: String, paths: [String]) async -> Bool {
        for path in paths {
            do {
                try await services.workspaceFiles.ignoreOnThisMac(path, in: root)
            } catch {
                delegate?.notice = .failure(title: "Not ignored", detail: Self.fileMessage(of: error))
                revision += 1
                return false
            }
        }
        if app?.preferencesApp.preferences(for: root).pendingLines.contains(line) == true {
            updatePreferences { $0.pendingLines.removeAll { $0 == line } }
        }
        revision += 1
        return true
    }

    /// Ignore everywhere on this place's machine: hides the shared line `line` from git there, as
    /// ``ignoreOnThisMac(_:)`` does for a synced line and ``ignoreOnThisMac(copyLine:paths:)`` for the files of a
    /// copied one git sees on this machine, which may differ from those of the machine the list showed.
    ///
    /// - Parameters:
    ///   - line: The shared line, as the list keeps it.
    ///   - mode: Its mode.
    /// - Returns: False, with a notice, when git could not tell the files of a copied line or a path could not be
    ///   written.
    @discardableResult
    package func ignoreSharedLine(_ line: String, mode: CopyMode) async -> Bool {
        switch mode {
        case .sync:
            return await ignoreOnThisMac(line)
        case .copy:
            let copied = snapshot().copy
            guard let visible = await services.workspaceFiles.visibleCopyPaths(copied, in: root) else {
                let detail = "Git could not tell which files \(line) brings."
                delegate?.notice = .failure(title: "Not ignored", detail: detail)
                return false
            }
            return await ignoreOnThisMac(copyLine: line, paths: visible[line] ?? [])
        }
    }

    /// What each copy pattern finds in the main checkout, for the list of Workspace settings.
    package func copyMatches(_ patterns: [String]) async -> [String: CopyMatch] {
        // A machine that cannot be asked finds nothing: the list shows no counts.
        (try? await services.workspaceSettings.copyMatches(patterns, in: root)) ?? [:]
    }

    /// What the copy pattern `pattern`, a glob in its last step such as `.env*`, finds in the main checkout, by path
    /// from its root, as ``copyMatches(_:)`` counts it; none when the folder it looks in is not there.
    ///
    /// - Throws: What the machine threw when it could not list the folder: `HostError`, `ProjectFilesError`.
    package func copyPatternPaths(_ pattern: String) async throws -> [String] {
        var steps = WorkspaceCopyList.normalizedPath(pattern).split(separator: "/").map(String.init)
        guard let name = steps.popLast() else { return [] }
        guard let client = delegate?.placeClient else { throw HostError.offline }
        let folder = steps.joined(separator: "/")
        let url = folder.isEmpty ? root : root.appending(path: folder, directoryHint: .isDirectory)
        let entries: [FolderEntry]
        do {
            entries = try await HostProjectFiles(client: client).entries(of: url)
        } catch ProjectFilesError.notFound {
            return []
        }
        return entries.filter { fnmatch(name, $0.name, 0) == 0 }.map {
            folder.isEmpty ? $0.name : "\(folder)/\($0.name)"
        }
        .sorted()
    }

    /// What lies directly in the folder `folder` of the main checkout, such as `.claude`, by name, true for a folder:
    /// git's own folder and a git worktree in it, such as an agent's copy, left out; empty when the folder is not
    /// there.
    ///
    /// - Returns: `nil` when the machine could not tell.
    package func entries(inSettingsFolder folder: String) async -> [String: Bool]? {
        guard let client = delegate?.placeClient else { return nil }
        let files = HostProjectFiles(client: client)
        let url = root.appending(path: folder, directoryHint: .isDirectory)
        let entries: [FolderEntry]
        do {
            entries = try await files.entries(of: url)
        } catch ProjectFilesError.notFound {
            return [:]
        } catch {
            return nil
        }
        var found: [String: Bool] = [:]
        for entry in entries where entry.name != ".git" && !entry.isLoop {
            if entry.isFolder {
                // A worktree's `.git` is a file: an agent's copy is never one of the files every machine shares.
                let git = url.appending(path: entry.name, directoryHint: .isDirectory).appending(path: ".git")
                let kind: FileKind?
                do {
                    kind = try await files.kind(of: git)
                } catch {
                    return nil
                }
                if kind == .file { continue }
            }
            found[entry.name] = entry.isFolder
        }
        return found
    }
}
