#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Drakkar keeps about a project between launches, even while the project is closed.
package struct ProjectPreferences: Sendable, Hashable, Codable {
    package var root: URL
    /// Command run in each new workspace, typed in Drakkar, such as `uv sync`.
    ///
    /// Used when the repository has no `.drakkar/workspace/workspace.json` and no setup of its file waits in
    /// ``pendingCommands``; it runs without asking unless ``commandsCheckScripts``.
    package var setupCommand: String?
    /// Command run in a workspace before it is removed, typed in Drakkar.
    package var teardownCommand: String?
    /// Command that brings a workspace to the full setup when the user or the agent asks, typed in Drakkar.
    package var fullSetupCommand: String?
    /// Patterns of untracked files copied into a new workspace, `nil` for the defaults: the machine's own list.
    package var copyPaths: [String]?
    /// Paths synced into new workspaces (``CopyMode/sync``) of the machine's own list; `nil` for settings kept
    /// before lines had modes, read as ``WorkspaceCopyList/init(stored:sync:removedPresets:)`` says.
    package var syncPaths: [String]?
    /// Presets the user removed from the machine's own list (``SyncPreset``), never synced again on their own.
    package var removedPresets: [String]
    /// The lines every machine of the project keeps the same, beside the machine's own; `nil` for none.
    ///
    /// The lists kept before there were two are the machine's own: each machine had the same one.
    package var sharedCopyList: SharedCopyList?
    /// What each machine held of each shared line when it was last in step with the others, by the line's normalized
    /// path, then by the machine's host id; kept by the Drakkar that syncs them (``SharedFilesSync``); `nil` for none,
    /// which keeps the entry of a project with no shared lines as it was.
    package var sharedFilesBaselines: [String: [String: SharedFilesBaseline]]?
    /// Commands moved from `.drakkar/workspace/workspace.json` before the user allowed them, waiting for Allow: each
    /// stands in for ``setupCommand``, ``teardownCommand`` or ``fullSetupCommand``, and the commands run only once
    /// approved.
    ///
    /// Drakkar 0.8.0 and before kept an agent's commands here too (``takeOldAgentCommands(files:settings:)``).
    package var pendingCommands: PendingWorkspaceCommands?
    /// An agent's change of the commands that waits for the user's answer; what works goes on working beside it.
    package var commandsRequest: WorkspaceCommandsRequest?
    /// Lines of the copy list an agent saved while git saw what they name: they wait for the user's Allow,
    /// which keeps those files out of git on this Mac.
    ///
    /// A synced line is kept normalized, a copied one as written: `/.env` and `.env` find different files.
    /// A mark stands for the line in the mode it had when marked. Kept here even when the copy list is in
    /// `.drakkar/workspace/workspace.json`: the mark is this Mac's.
    package var pendingLines: [String]
    /// Lines an agent asked every machine of the project to keep the same: each waits for the user's Allow in
    /// Workspace settings and is neither shared nor synced until then; `nil` for none.
    ///
    /// The machine's own, as the Allow is given where the agent asked: the replica never brings it to another machine.
    package var pendingSharedList: SharedCopyList?
    /// True when ``setupCommand``, ``teardownCommand`` and ``fullSetupCommand`` are ones the user allowed
    /// rather than typed.
    ///
    /// They run only while `.drakkar/workspace/`'s scripts are the ones approved with them in ``approvedCommands``.
    package var commandsCheckScripts: Bool
    /// The user answered the question about setting up the project's workspaces.
    package var workspaceSetupAnswered: Bool
    /// Each set of commands from the repository the user allowed to run, as exact text.
    package var approvedCommands: [WorkspaceCommands]
    /// Each set of commands from the repository the user answered with Skip, as exact text: neither runs, and
    /// "Run this setup?" does not come back for them until the commands change.
    package var skippedCommands: [WorkspaceCommands]
    /// Names the user gave workspaces with Rename, by the workspace's folder path.
    package var workspaceNames: [String: String]
    package var copySessions: [String: String]?
    /// Ids of the Claude Code sessions starred in the Sessions list, sorted.
    ///
    /// Drakkar keeps them itself: nothing is written into Claude Code's files.
    package var favouriteSessions: [String]
    /// Whether the Sessions list shows only the favourites.
    package var favouritesOnly: Bool
    /// Which sessions started through the SDK the Sessions list keeps, `nil` for all of them.
    package var sdkSessions: SDKSessionsFilter?
    /// Full names of the branches starred in the branch menu and the Git log, sorted.
    ///
    /// Drakkar keeps them itself: nothing is written into git.
    package var favouriteBranches: [String]
    /// Full names of default branches whose star the user took off, sorted.
    package var unstarredBranches: [String]
    /// The branch type chosen for the project's last new workspace, such as `feature`.
    package var lastBranchType: String?
    /// The user chose "Don't show again" on the warning that `.env` points at the main database.
    package var hideSharedDatabaseWarning: Bool
    /// Slug of the flow claude follows in this project, `nil` for the default flow.
    ///
    /// Kept here rather than in `flows/` because it names a folder on this Mac.
    package var flow: String?
    /// The user answered Start to "Start them for this project?": the project's language servers,
    /// which can run its build scripts and plugins, start without asking.
    ///
    /// Covers every copy of the project, its workspaces and agent copies alike. A project saved by
    /// an earlier Drakkar has none and is asked once.
    package var languageServersAllowed: Bool
    /// Folders the project leaves out beside those of every project, marked in its Files tree: a path from the root,
    /// `/docker` at the root and `storage/app` deeper (``ExcludedFolders/mark(for:)``).
    package var excludedFolders: [String]
    /// Lines of every project's excluded folders the project does not leave out, such as `/vendor`.
    package var includedFolders: [String]
    /// The user last chose Kept local for `.drakkar/workspace/`: "Move settings to the project?" starts on it, so
    /// moving back and forth keeps the folder out of git as it was.
    package var drakkarFolderKeptLocal: Bool

    // Fields came without a new version: an older Drakkar that drops them only loses those settings.
    // The hash-only `approvedCommandHashes` and `skippedCommandHashes` of earlier builds are not read:
    // a hash cannot show which text was approved, so those commands are asked about again.
    private enum CodingKeys: String, CodingKey {
        case root, setupCommand, teardownCommand, copyPaths, syncPaths, removedPresets, approvedCommands
        case skippedCommands
        case workspaceNames, copySessions, favouriteSessions, favouritesOnly, lastBranchType, hideSharedDatabaseWarning,
            flow
        case languageServersAllowed, favouriteBranches, unstarredBranches
        case pendingCommands, commandsCheckScripts, workspaceSetupAnswered, drakkarFolderKeptLocal
        case excludedFolders, includedFolders, sdkSessions
        case commandsRequest, fullSetupCommand, sharedCopyList, sharedFilesBaselines, pendingSharedList
        // The key saved preferences already use.
        case pendingLines = "pendingSyncPaths"
    }

    package init(
        root: URL,
        setupCommand: String? = nil,
        teardownCommand: String? = nil,
        fullSetupCommand: String? = nil,
        copyPaths: [String]? = nil,
        syncPaths: [String]? = nil,
        removedPresets: [String] = [],
        sharedCopyList: SharedCopyList? = nil,
        sharedFilesBaselines: [String: [String: SharedFilesBaseline]]? = nil,
        pendingCommands: PendingWorkspaceCommands? = nil,
        commandsRequest: WorkspaceCommandsRequest? = nil,
        pendingLines: [String] = [],
        pendingSharedList: SharedCopyList? = nil,
        commandsCheckScripts: Bool = false,
        workspaceSetupAnswered: Bool = false,
        approvedCommands: [WorkspaceCommands] = [],
        skippedCommands: [WorkspaceCommands] = [],
        workspaceNames: [String: String] = [:],
        copySessions: [String: String]? = nil,
        favouriteSessions: [String] = [],
        favouritesOnly: Bool = false,
        sdkSessions: SDKSessionsFilter? = nil,
        lastBranchType: String? = nil,
        hideSharedDatabaseWarning: Bool = false,
        flow: String? = nil,
        languageServersAllowed: Bool = false,
        favouriteBranches: [String] = [],
        unstarredBranches: [String] = [],
        drakkarFolderKeptLocal: Bool = false,
        excludedFolders: [String] = [],
        includedFolders: [String] = []
    ) {
        self.root = root
        self.setupCommand = setupCommand
        self.teardownCommand = teardownCommand
        self.fullSetupCommand = fullSetupCommand
        self.copyPaths = copyPaths
        self.syncPaths = syncPaths
        self.removedPresets = removedPresets
        self.sharedCopyList = sharedCopyList
        self.sharedFilesBaselines = sharedFilesBaselines
        self.pendingCommands = pendingCommands
        self.commandsRequest = commandsRequest
        self.pendingLines = pendingLines
        self.pendingSharedList = pendingSharedList
        self.commandsCheckScripts = commandsCheckScripts
        self.workspaceSetupAnswered = workspaceSetupAnswered
        self.approvedCommands = approvedCommands
        self.skippedCommands = skippedCommands
        self.workspaceNames = workspaceNames
        self.copySessions = copySessions
        self.favouriteSessions = favouriteSessions
        self.favouritesOnly = favouritesOnly
        self.sdkSessions = sdkSessions
        self.lastBranchType = lastBranchType
        self.hideSharedDatabaseWarning = hideSharedDatabaseWarning
        self.flow = flow
        self.languageServersAllowed = languageServersAllowed
        self.favouriteBranches = favouriteBranches
        self.unstarredBranches = unstarredBranches
        self.drakkarFolderKeptLocal = drakkarFolderKeptLocal
        self.excludedFolders = excludedFolders
        self.includedFolders = includedFolders
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        root = try container.decode(URL.self, forKey: .root)
        setupCommand = try? container.decodeIfPresent(String.self, forKey: .setupCommand)
        // Workspace settings are easy to enter again: a bad value drops one, not the project's entry.
        teardownCommand = try? container.decodeIfPresent(String.self, forKey: .teardownCommand)
        fullSetupCommand = try? container.decodeIfPresent(String.self, forKey: .fullSetupCommand)
        copyPaths = try? container.decodeIfPresent([String].self, forKey: .copyPaths)
        syncPaths = try? container.decodeIfPresent([String].self, forKey: .syncPaths)
        removedPresets = (try? container.decodeIfPresent([String].self, forKey: .removedPresets)) ?? []
        sharedCopyList = try? container.decodeIfPresent(SharedCopyList.self, forKey: .sharedCopyList)
        // Unreadable, every machine holding files of a line counts as changed: the user chooses once.
        sharedFilesBaselines = try? container.decodeIfPresent(
            [String: [String: SharedFilesBaseline]].self,
            forKey: .sharedFilesBaselines
        )
        // Unreadable, the commands waiting for Allow are gone and the user's own run: nothing runs
        // that the user did not type or allow.
        pendingCommands = try? container.decodeIfPresent(PendingWorkspaceCommands.self, forKey: .pendingCommands)
        commandsRequest = try? container.decodeIfPresent(WorkspaceCommandsRequest.self, forKey: .commandsRequest)
        // Unreadable, the lines no longer wait: they show as any line git sees.
        pendingLines = (try? container.decodeIfPresent([String].self, forKey: .pendingLines)) ?? []
        // Unreadable, the agent's lines no longer wait: nothing is shared that the user did not allow.
        pendingSharedList = try? container.decodeIfPresent(SharedCopyList.self, forKey: .pendingSharedList)
        // Present but unreadable, the scripts are still checked: at worst the user is asked again.
        commandsCheckScripts =
            (try? container.decodeIfPresent(Bool.self, forKey: .commandsCheckScripts))
            ?? container.contains(.commandsCheckScripts)
        workspaceSetupAnswered =
            (try? container.decodeIfPresent(Bool.self, forKey: .workspaceSetupAnswered)) ?? false
        approvedCommands = (try? container.decodeIfPresent([WorkspaceCommands].self, forKey: .approvedCommands)) ?? []
        skippedCommands = (try? container.decodeIfPresent([WorkspaceCommands].self, forKey: .skippedCommands)) ?? []
        workspaceNames = (try? container.decodeIfPresent([String: String].self, forKey: .workspaceNames)) ?? [:]
        copySessions = try? container.decodeIfPresent([String: String].self, forKey: .copySessions)
        // Stars are a convenience: a value this Drakkar cannot read drops them, not the project's entry.
        favouriteSessions = (try? container.decodeIfPresent([String].self, forKey: .favouriteSessions)) ?? []
        favouritesOnly = (try? container.decodeIfPresent(Bool.self, forKey: .favouritesOnly)) ?? false
        sdkSessions = try? container.decodeIfPresent(SDKSessionsFilter.self, forKey: .sdkSessions)
        lastBranchType = try? container.decodeIfPresent(String.self, forKey: .lastBranchType)
        hideSharedDatabaseWarning =
            (try? container.decodeIfPresent(Bool.self, forKey: .hideSharedDatabaseWarning)) ?? false
        // An unreadable choice falls back to the default flow, not a lost project entry.
        flow = try? container.decodeIfPresent(String.self, forKey: .flow)
        // An unreadable answer is asked again: one click, and no server runs without the user knowing.
        languageServersAllowed =
            (try? container.decodeIfPresent(Bool.self, forKey: .languageServersAllowed)) ?? false
        favouriteBranches = (try? container.decodeIfPresent([String].self, forKey: .favouriteBranches)) ?? []
        unstarredBranches = (try? container.decodeIfPresent([String].self, forKey: .unstarredBranches)) ?? []
        // Unreadable, the move dialog starts on Committed, as it does for a project never kept local.
        drakkarFolderKeptLocal =
            (try? container.decodeIfPresent(Bool.self, forKey: .drakkarFolderKeptLocal)) ?? false
        // Unreadable, the project leaves out what every project does: one right click marks a folder again.
        excludedFolders = (try? container.decodeIfPresent([String].self, forKey: .excludedFolders)) ?? []
        includedFolders = (try? container.decodeIfPresent([String].self, forKey: .includedFolders)) ?? []
    }

    /// True when there is nothing to keep.
    package var isEmpty: Bool {
        setupCommand == nil && teardownCommand == nil && fullSetupCommand == nil && copyPaths == nil && syncPaths == nil
            && removedPresets.isEmpty && sharedCopyList == nil && sharedFilesBaselines == nil
            && pendingCommands == nil && commandsRequest == nil && pendingLines.isEmpty && pendingSharedList == nil
            && !commandsCheckScripts && !workspaceSetupAnswered && approvedCommands.isEmpty
            && skippedCommands.isEmpty && workspaceNames.isEmpty && copySessions == nil && favouriteSessions.isEmpty
            && !favouritesOnly && sdkSessions == nil
            && lastBranchType == nil && !hideSharedDatabaseWarning && flow == nil && !languageServersAllowed
            && favouriteBranches.isEmpty && unstarredBranches.isEmpty && !drakkarFolderKeptLocal
            && excludedFolders.isEmpty && includedFolders.isEmpty
    }
}
