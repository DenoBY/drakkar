import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Gives an agent's copy, which an agent's `worktree-create` hook just made or reused (`/copy`), the files of the
/// workspace it was made from: links to the project's synced roots, and a new copy the copied files.
///
/// The copy names everything itself: its marker names the workspace it was made from and its project, whose
/// workspace settings and preferences on this host give the lists, the ones new workspaces get.
struct AgentCopyFiller: Sendable {
    /// What a copy into an agent's copy brings: the project's lists, of the workspace it was made from.
    struct Lists: Sendable, Hashable {
        /// The project's copied lines, in gitignore syntax.
        var patterns: [String]
        /// The paths the project syncs (``WorkspaceCopyList/syncedRoots``): linked to the parent's.
        var synced: [String] = []
        /// The copied lines an agent saved that wait for the user's Allow while git sees their files
        /// (``ProjectWorkspaceSettings/markedCopyLines(_:)``): what the parent's git sees of them is not copied.
        var marked: [String] = []
    }

    /// The machine's git, which tells which copies are worktrees of which project.
    let git: any GitClient
    /// The machine, which runs the link script and makes the copies.
    let platform: any HostPlatform
    /// The agents whose files make the copy list's presets and are never carried.
    let agents: AgentRegistry
    /// The projects' preferences, with the lists the user set in Drakkar.
    let preferences: PreferencesStore

    /// Links the synced roots of the project of `copy` into it from the workspace it was made from, then, unless
    /// `reused`, copies the copy list from there.
    ///
    /// - Returns: What was copied and what failed.
    /// - Throws: `WorktreeError.notAWorkspace` when the folder is not a copy a `worktree-create` hook made in
    ///   its project; `WorktreeError.syncedFilesNotLinked` when the links could not be made.
    func fill(_ copy: URL, reused: Bool) async throws(WorktreeError) -> WorkspaceFileCopier.Result {
        let origin = try await origin(of: copy)
        let files = WorkspaceSettingsDisk.files(
            of: origin.project,
            copyListFiles: agents.copyListFiles,
            log: platform.log
        )
        let preferences = await preferences.entry(for: origin.project)
        let settings = ProjectWorkspaceSettings.read(files, preferences: preferences, agents: agents)
        let lists = Lists(
            patterns: settings.copy,
            synced: settings.syncedRoots,
            marked: settings.markedCopyLines(preferences.pendingLines)
        )
        return try await fill(copy, from: origin.parent, lists: lists, reused: reused)
    }

    /// Links `lists.synced` of `parent` into `copy` (``AgentFileLinks``), then, unless `reused`, copies the files
    /// `lists.patterns` names from there, but those of `lists.marked` the parent's git sees, and the parent's
    /// `.drakkar/workspace/` when the copy has none.
    ///
    /// A synced root not linked because git would see the link is cloned with the copied files instead: its edits
    /// then stay in the copy, but the agent has the files. Cancelled, the copy stops after the file it is on.
    ///
    /// - Returns: What was copied and what failed.
    /// - Throws: `WorktreeError.syncedFilesNotLinked` when the links could not be made: nothing is copied then,
    ///   so the hook's own links find the roots free.
    func fill(
        _ copy: URL,
        from parent: URL,
        lists: Lists,
        reused: Bool
    ) async throws(WorktreeError) -> WorkspaceFileCopier.Result {
        // The links first: the copy never writes through them, so `.claude/settings.local.json` stays the
        // parent's, as the rest of `.claude`.
        guard
            let visible = await AgentFileLinks.link(
                parent: parent,
                copy: copy,
                roots: lists.synced,
                runner: platform.processes,
                log: platform.log
            )
        else { throw .syncedFilesNotLinked(copy) }
        guard !reused else { return WorkspaceFileCopier.Result() }
        var patterns = WorkspaceConfig.withoutDrakkarFolder(lists.patterns) + visible.map { "/" + $0 }
        // As a workspace gets the main checkout's: a `.drakkar/workspace/` the branch brings, tracked files and
        // all, stays the branch's.
        if !Self.exists(DrakkarFolder.workspacePath, in: copy), Self.exists(DrakkarFolder.workspacePath, in: parent) {
            patterns.append("/\(DrakkarFolder.workspacePath)/")
        }
        let linked = lists.synced.map(WorkspaceCopyList.normalizedPath).filter { !visible.contains($0) }
        return await WorkspaceFileCopier(git: git, agents: agents, platform: platform)
            .copy(patterns, from: parent, to: copy, synced: linked, marked: lists.marked, progress: nil)
    }

    /// Returns the workspace a copy was made from and its project's main checkout, as the hook's marker names
    /// them, once the copy proves to be the hook's in that project: a linked worktree whose marker says
    /// `subagent`, sharing git's data with the marker's parent and project.
    ///
    /// - Throws: `WorktreeError.notAWorkspace` for any other folder.
    func origin(of copy: URL) async throws(WorktreeError) -> (parent: URL, project: URL) {
        guard let gitdir = AgentFilesSync.linkedGitdir(of: copy),
            let marker = WorktreeMarkers.read(gitdir: gitdir, log: platform.log), marker.createdBy == .subagent,
            let parentPath = marker.parent,
            let named = WorktreeEntries.worktreeDotGit(gitdir: gitdir),
            Self.realPath(named.deletingLastPathComponent()) == Self.realPath(copy)
        else { throw .notAWorkspace(copy) }
        let parent = URL(filePath: parentPath, directoryHint: .isDirectory)
        let project = URL(filePath: marker.projectRoot, directoryHint: .isDirectory)
        guard Self.realPath(parent) != Self.realPath(copy),
            let common = try? await git.commonDir(in: copy),
            let parentCommon = try? await git.commonDir(in: parent),
            let projectCommon = try? await git.commonDir(in: project),
            Set([common, parentCommon, projectCommon].map(Self.realPath)).count == 1
        else { throw .notAWorkspace(copy) }
        return (parent, project)
    }

    private static func realPath(_ url: URL) -> String {
        let path = DiskFiles.realPath(url.standardizedFileURL.path(percentEncoded: false))
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private static func exists(_ relative: String, in folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: relative).path(percentEncoded: false), &info) == 0
    }
}
