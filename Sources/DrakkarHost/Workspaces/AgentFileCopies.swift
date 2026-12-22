import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Gives a new workspace its own copy of the synced files that git ignores (the project's synced roots,
/// ``WorkspaceCopyList/syncedRoots``), from its base, and records them as the snapshot ``AgentFilesSync``
/// carries edits against.
///
/// `git worktree add` checks out tracked files only, so a project that keeps `CLAUDE.md` and `.claude/`
/// out of git gave its workspaces no instructions or skills. The host runs this POSIX `sh` function for each new
/// workspace; an agent copy gets links instead.
///
/// Everything it writes is a copy (a clone where the disk can), so an agent in the workspace edits only
/// its files; the main checkout's change only when Merge carries a merged workspace's edits back.
enum AgentFileCopies {
    /// `provide_agent_files <base> <new copy> <root>...`: says nothing on stdout; fails when git or the disk did,
    /// with their words on stderr, keeping what it copied and recorded by then.
    ///
    /// The base is the checkout the copy is made from: the main checkout, or a workspace whose own agent
    /// files have a record (`AF_BASE_SYNCED` set). A workspace without one (made with links by an earlier
    /// Drakkar, or by hand) gives way to the main checkout, and the copy gets no record: it is never synced.
    ///
    /// A file root such as `CLAUDE.md` is taken when git ignores it in both and the workspace does not
    /// track it; it is copied when the base has it and the workspace has nothing by that name. A folder
    /// root such as `.claude` gets a real folder, not one copy: git's `.claude/` pattern matches only
    /// folders. The folder is kept only when git ignores it in the workspace too, and gets a copy of each
    /// entry of the base's it lacks, except the set's never-carried ones (the agent's own copies, the
    /// per-workspace `settings.local.json` the copy step copies). A folder with tracked files (a branch
    /// keeps part of it in git) gets nothing, so what an agent adds there stays visible to git; a
    /// workspace inside the base's folder root gets no folder root: that would loop. A root inside a
    /// folder, such as `docs/private`, gets the folders above it, unless one of them is a link in the
    /// workspace: a write there would land outside it.
    ///
    /// The snapshot holds what the workspace starts with of each entry the base has, the copy step's
    /// version where it made one, in `<gitdir>/drakkar-agent-files/` beside Drakkar's marker, with
    /// `state.json` (``AgentFilesRecord``): its HEAD, where it forked from the base's HEAD. A worktree
    /// that already has the folder is left as it is. Agent copies an earlier Drakkar made this way keep
    /// their snapshot and are synced as before.
    ///
    /// With `AF_STORE` set the copy is the folder of a workspace without git, from a base without git: every
    /// root the base has is taken, and the snapshot and record go to `AF_STORE` (``WorkspaceNotes``).
    ///
    /// - Parameters:
    ///   - files: The agent whose record the copies get, and whose never-carried entries are never copied.
    ///   - clones: Whether `cp` clones (`-c`, macOS): elsewhere it makes plain copies.
    /// - Returns: The function's text.
    static func shellFunction(files: AgentFileSet, clones: Bool) -> String {
        [provideFunction(files), rootChecks, copyWithoutRepositories(clones: clones), rootCopies(files)]
            .joined(separator: "\n\n")
    }

    /// Runs ``shellFunction(files:clones:)`` for a workspace that was just added.
    ///
    /// - Parameters:
    ///   - base: The checkout it was made from: the main checkout or the parent workspace.
    ///   - copy: The new worktree.
    ///   - roots: The paths to sync, normalized (``WorkspaceCopyList/syncedRoots``); passed as arguments,
    ///     never written into the script.
    ///   - files: The agent whose record the copies get (``shellFunction(files:clones:)``).
    ///   - platform: Runs `/bin/sh`; on macOS `cp` clones.
    @concurrent
    static func provide(
        from base: URL,
        into copy: URL,
        roots: [String],
        files: AgentFileSet,
        platform: any HostPlatform
    ) async {
        // A glob or a step out of the checkout is no path to sync.
        let roots = roots.map(WorkspaceCopyList.normalizedPath).filter(WorkspaceCopyList.namesOnePath)
        guard !roots.isEmpty else { return }
        let clones = platform.system.os == "macos"
        let script = shellFunction(files: files, clones: clones) + "\nprovide_agent_files \"$@\"\n"
        var environment = ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"]
        // Read here rather than by git in the script, where a git that failed took the main checkout without a word.
        let baseStore = AgentFilesSync.linkedGitdir(of: base)?
            .appending(path: AgentFilesRecord.folderName, directoryHint: .isDirectory)
        if let baseStore, AgentFilesSync.hasRecordFile(in: baseStore) {
            environment["AF_BASE_SYNCED"] = "1"
        }
        if let notes = WorkspaceNotes.folder(of: copy) {
            do {
                try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            } catch {
                platform.log.error("No notes for the agent files", error: error)
                return
            }
            environment["AF_STORE"] = notes.appending(path: AgentFilesRecord.folderName).path(percentEncoded: false)
        }
        do {
            let result = try await platform.processes.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: [
                        "-c", script, "sh", base.path(percentEncoded: false), copy.path(percentEncoded: false),
                    ] + roots,
                    environment: environment,
                    timeout: .seconds(120)
                )
            )
            if !result.succeeded {
                platform.log.error("Copying the agent files failed", detail: result.stderrText)
            }
        } catch {
            // The agent in the workspace then runs without the ignored instructions.
            platform.log.error("Copying the agent files failed", error: error)
        }
    }
}
