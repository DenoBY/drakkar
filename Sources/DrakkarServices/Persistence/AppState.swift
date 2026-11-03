import DrakkarCore
import Foundation

/// What Drakkar restores on the next launch: Welcome, windows, tabs, splits and agent sessions.
package struct AppState: Sendable, Hashable, Codable {
    /// Version of the file layout; a file from a newer Drakkar is not read.
    ///
    /// Version 2 added `projectPreferences`, version 3 `closedProjects`; older files load without them.
    /// `panels` and `workspaceGroups` came without a new version: an older Drakkar that drops them only
    /// resets the sizes and forgets which workspaces are of several repositories; `Project.lastOpened` too:
    /// such a Drakkar only forgets when projects were opened; `scratch` too: such a Drakkar only forgets the
    /// Scratch sessions. The `links` of linked workspaces, gone from Drakkar, are not read: their members open
    /// as workspaces of their own.
    package static let currentVersion = 3

    package var version = Self.currentVersion
    /// Projects listed on Welcome, in order; `Project.group` puts a project in a group.
    package var projects: [Project]
    /// Welcome groups in display order, empty ones included.
    package var groups: [ProjectGroup]
    /// Open windows, front to back.
    package var windows: [WindowLayout]
    /// What Drakkar keeps about each project, open or not.
    package var projectPreferences: [ProjectPreferences]
    /// Tabs of projects that are not open in a window; they come back when the project opens.
    package var closedProjects: [ProjectLayout]
    /// Sizes the user dragged the sidebar, the Git log and the resizable dialogs to, shared by every window.
    package var panels: PanelSizes
    /// Workspaces of folders of several repositories.
    package var workspaceGroups: [WorkspaceGroup]
    /// The sessions of the Scratch agent; `nil` before its first.
    package var scratch: ScratchState?

    private enum CodingKeys: String, CodingKey {
        case version, projects, groups, windows, projectPreferences, closedProjects, panels, workspaceGroups
        case scratch
    }

    package init(
        projects: [Project] = [],
        groups: [ProjectGroup] = [],
        windows: [WindowLayout] = [],
        projectPreferences: [ProjectPreferences] = [],
        closedProjects: [ProjectLayout] = [],
        panels: PanelSizes = PanelSizes(),
        workspaceGroups: [WorkspaceGroup] = [],
        scratch: ScratchState? = nil
    ) {
        self.projects = projects
        self.groups = groups
        self.windows = windows
        self.projectPreferences = projectPreferences
        self.closedProjects = closedProjects
        self.panels = panels
        self.workspaceGroups = workspaceGroups
        self.scratch = scratch
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        projects = try container.decodeEach(Project.self, forKey: .projects)
        groups = try container.decodeEach(ProjectGroup.self, forKey: .groups)
        windows = try container.decodeEach(WindowLayout.self, forKey: .windows)
        projectPreferences =
            try container.decodeEachIfPresent(ProjectPreferences.self, forKey: .projectPreferences) ?? []
        closedProjects = try container.decodeEachIfPresent(ProjectLayout.self, forKey: .closedProjects) ?? []
        // Only sizes: a value this Drakkar cannot read falls back to the defaults rather than
        // failing the whole file and losing the windows.
        panels = (try? container.decodeIfPresent(PanelSizes.self, forKey: .panels)) ?? PanelSizes()
        // The members' markers keep the group id, so the root finds its workspaces again without the list.
        workspaceGroups = (try? container.decodeIfPresent([WorkspaceGroup].self, forKey: .workspaceGroups)) ?? []
        // Only the list of its sessions: their transcripts stay with the agent.
        scratch = (try? container.decodeIfPresent(ScratchState.self, forKey: .scratch)) ?? nil
    }
}

/// The sessions of the Scratch agent, which outlive the window and Drakkar.
package struct ScratchState: Sendable, Hashable, Codable {
    /// The session the window continues on its next open; `nil` before the first.
    package var currentSession: String?
    /// Every session the agent ran, newest first; a resumed session must start in its folder.
    package var sessions: [ScratchSessionRecord]

    package init(currentSession: String? = nil, sessions: [ScratchSessionRecord] = []) {
        self.currentSession = currentSession
        self.sessions = sessions
    }
}

/// A session of the Scratch agent and the folder it runs in.
package struct ScratchSessionRecord: Sendable, Hashable, Codable {
    package var id: String
    package var folder: URL

    package init(id: String, folder: URL) {
        self.id = id
        self.folder = folder
    }
}

/// Sizes the user dragged the window's panels and dialogs to; `nil` keeps the default size.
package struct PanelSizes: Sendable, Hashable, Codable {
    /// Width of the sidebar in points, one width in every mode so it does not jump.
    package var sidebarWidth: Double?
    /// Height of the Git log panel in points.
    package var gitLogHeight: Double?
    /// Width of the branches column of the Git log panel in points.
    package var gitTreeWidth: Double?
    /// Width of the commit details column of the Git log panel in points.
    package var gitDetailsWidth: Double?
    /// Share of the commit details column's height its files take, from 0 to 1; the message has the rest.
    package var gitCommitFilesShare: Double?
    /// Width of the commits column of the Push dialog in points.
    package var pushCommitsWidth: Double?
    /// Width of the PROMPTS column of the Session screen in points.
    package var sessionPromptsWidth: Double?
    /// Sizes of the resizable dialogs by dialog, such as `commit`; a dialog not listed opens at its default size.
    package var dialogs: [String: DialogSize]
    /// Where the user left the Scratch window and how large they made it; `nil` keeps its default frame.
    package var scratchWindow: ScratchPanelFrame?

    // `reviewFilesWidth` of the Review tab's column is gone with the tab and ignored when read, as is
    // `scratchPanel`, a frame inside a project window, which says nothing of where a window goes on the screens.
    private enum CodingKeys: String, CodingKey {
        case sidebarWidth, gitLogHeight, gitTreeWidth, gitDetailsWidth, gitCommitFilesShare, pushCommitsWidth
        case sessionPromptsWidth, dialogs, scratchWindow
    }

    package init(
        sidebarWidth: Double? = nil,
        gitLogHeight: Double? = nil,
        gitTreeWidth: Double? = nil,
        gitDetailsWidth: Double? = nil,
        gitCommitFilesShare: Double? = nil,
        pushCommitsWidth: Double? = nil,
        sessionPromptsWidth: Double? = nil,
        dialogs: [String: DialogSize] = [:],
        scratchWindow: ScratchPanelFrame? = nil
    ) {
        self.sidebarWidth = sidebarWidth
        self.gitLogHeight = gitLogHeight
        self.gitTreeWidth = gitTreeWidth
        self.gitDetailsWidth = gitDetailsWidth
        self.gitCommitFilesShare = gitCommitFilesShare
        self.pushCommitsWidth = pushCommitsWidth
        self.sessionPromptsWidth = sessionPromptsWidth
        self.dialogs = dialogs
        self.scratchWindow = scratchWindow
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A size this Drakkar cannot read is the default size, not a broken file.
        sidebarWidth = try? container.decodeIfPresent(Double.self, forKey: .sidebarWidth)
        gitLogHeight = try? container.decodeIfPresent(Double.self, forKey: .gitLogHeight)
        gitTreeWidth = try? container.decodeIfPresent(Double.self, forKey: .gitTreeWidth)
        gitDetailsWidth = try? container.decodeIfPresent(Double.self, forKey: .gitDetailsWidth)
        gitCommitFilesShare = try? container.decodeIfPresent(Double.self, forKey: .gitCommitFilesShare)
        pushCommitsWidth = try? container.decodeIfPresent(Double.self, forKey: .pushCommitsWidth)
        sessionPromptsWidth = try? container.decodeIfPresent(Double.self, forKey: .sessionPromptsWidth)
        let dialogs = try? container.decodeIfPresent([String: ReadableSize].self, forKey: .dialogs)
        self.dialogs = (dialogs ?? nil)?.compactMapValues(\.size) ?? [:]
        scratchWindow = try? container.decodeIfPresent(ScratchPanelFrame.self, forKey: .scratchWindow)
    }

    /// A dialog's size, or `nil` when this Drakkar cannot read it: one bad size costs only its dialog.
    private struct ReadableSize: Decodable {
        let size: DialogSize?

        init(from decoder: any Decoder) throws {
            size = try? DialogSize(from: decoder)
        }
    }
}

/// What Drakkar keeps about a project between launches, even while the project is closed.
package struct ProjectPreferences: Sendable, Hashable, Codable {
    package var root: URL
    /// Command run in each new workspace, typed in Drakkar, such as `uv sync`.
    ///
    /// Used when the repository has no `.drakkar/workspace.json` and no new setup waits in ``pendingCommands``;
    /// it runs without asking unless ``commandsCheckScripts``.
    package var setupCommand: String?
    /// Command run in a workspace before it is removed, typed in Drakkar.
    package var teardownCommand: String?
    /// Command that brings a workspace to the full setup when the user or the agent asks, typed in Drakkar.
    package var fullSetupCommand: String?
    /// Patterns of untracked files copied into a new workspace, `nil` for the defaults.
    package var copyPaths: [String]?
    /// Paths synced into new workspaces (``CopyMode/sync``); `nil` for settings kept before lines had
    /// modes, read as ``WorkspaceCopyList/init(stored:sync:removedPresets:)`` says.
    package var syncPaths: [String]?
    /// Presets the user removed from the copy list (``SyncPreset``), never synced again on their own.
    package var removedPresets: [String]
    /// Commands the user did not type waiting for Allow.
    ///
    /// While there each new text stands in for ``setupCommand``, ``teardownCommand`` or ``fullSetupCommand``,
    /// and the commands run only once approved; one waiting to go leaves the user's in place, running.
    package var pendingCommands: PendingWorkspaceCommands?
    /// Lines of the copy list an agent saved while git saw what they name: they wait for the user's Allow,
    /// which keeps those files out of git on this Mac.
    ///
    /// A synced line is kept normalized, a copied one as written: `/.env` and `.env` find different files.
    /// A mark stands for the line in the mode it had when marked. Kept here even when the copy list is in
    /// `.drakkar/workspace.json`: the mark is this Mac's.
    package var pendingLines: [String]
    /// True when ``setupCommand``, ``teardownCommand`` and ``fullSetupCommand`` are ones the user allowed
    /// rather than typed.
    ///
    /// They run only while `.drakkar/`'s scripts are the ones approved with them in ``approvedCommands``.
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
    /// Ids of the Claude Code sessions starred in the Sessions list, sorted.
    ///
    /// Drakkar keeps them itself: nothing is written into Claude Code's files.
    package var favouriteSessions: [String]
    /// Whether the Sessions list shows only the favourites.
    package var favouritesOnly: Bool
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
    /// The user last chose Kept local for `.drakkar/`: "Move settings to the project?" starts on it, so
    /// moving back and forth keeps the folder out of git as it was.
    package var drakkarFolderKeptLocal: Bool

    // Fields came without a new version: an older Drakkar that drops them only loses those settings.
    // The hash-only `approvedCommandHashes` and `skippedCommandHashes` of earlier builds are not read:
    // a hash cannot show which text was approved, so those commands are asked about again.
    private enum CodingKeys: String, CodingKey {
        case root, setupCommand, teardownCommand, copyPaths, syncPaths, removedPresets, approvedCommands
        case skippedCommands
        case workspaceNames, favouriteSessions, favouritesOnly, lastBranchType, hideSharedDatabaseWarning, flow
        case languageServersAllowed, favouriteBranches, unstarredBranches
        case pendingCommands, commandsCheckScripts, workspaceSetupAnswered, drakkarFolderKeptLocal
        case fullSetupCommand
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
        pendingCommands: PendingWorkspaceCommands? = nil,
        pendingLines: [String] = [],
        commandsCheckScripts: Bool = false,
        workspaceSetupAnswered: Bool = false,
        approvedCommands: [WorkspaceCommands] = [],
        skippedCommands: [WorkspaceCommands] = [],
        workspaceNames: [String: String] = [:],
        favouriteSessions: [String] = [],
        favouritesOnly: Bool = false,
        lastBranchType: String? = nil,
        hideSharedDatabaseWarning: Bool = false,
        flow: String? = nil,
        languageServersAllowed: Bool = false,
        favouriteBranches: [String] = [],
        unstarredBranches: [String] = [],
        drakkarFolderKeptLocal: Bool = false
    ) {
        self.root = root
        self.setupCommand = setupCommand
        self.teardownCommand = teardownCommand
        self.fullSetupCommand = fullSetupCommand
        self.copyPaths = copyPaths
        self.syncPaths = syncPaths
        self.removedPresets = removedPresets
        self.pendingCommands = pendingCommands
        self.pendingLines = pendingLines
        self.commandsCheckScripts = commandsCheckScripts
        self.workspaceSetupAnswered = workspaceSetupAnswered
        self.approvedCommands = approvedCommands
        self.skippedCommands = skippedCommands
        self.workspaceNames = workspaceNames
        self.favouriteSessions = favouriteSessions
        self.favouritesOnly = favouritesOnly
        self.lastBranchType = lastBranchType
        self.hideSharedDatabaseWarning = hideSharedDatabaseWarning
        self.flow = flow
        self.languageServersAllowed = languageServersAllowed
        self.favouriteBranches = favouriteBranches
        self.unstarredBranches = unstarredBranches
        self.drakkarFolderKeptLocal = drakkarFolderKeptLocal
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
        // Unreadable, the commands waiting for Allow are gone and the user's own run: nothing runs
        // that the user did not type or allow.
        pendingCommands = try? container.decodeIfPresent(PendingWorkspaceCommands.self, forKey: .pendingCommands)
        // Unreadable, the lines no longer wait: they show as any line git sees.
        pendingLines = (try? container.decodeIfPresent([String].self, forKey: .pendingLines)) ?? []
        // Present but unreadable, the scripts are still checked: at worst the user is asked again.
        commandsCheckScripts =
            (try? container.decodeIfPresent(Bool.self, forKey: .commandsCheckScripts))
            ?? container.contains(.commandsCheckScripts)
        workspaceSetupAnswered =
            (try? container.decodeIfPresent(Bool.self, forKey: .workspaceSetupAnswered)) ?? false
        approvedCommands = (try? container.decodeIfPresent([WorkspaceCommands].self, forKey: .approvedCommands)) ?? []
        skippedCommands = (try? container.decodeIfPresent([WorkspaceCommands].self, forKey: .skippedCommands)) ?? []
        workspaceNames = (try? container.decodeIfPresent([String: String].self, forKey: .workspaceNames)) ?? [:]
        // Stars are a convenience: a value this Drakkar cannot read drops them, not the project's entry.
        favouriteSessions = (try? container.decodeIfPresent([String].self, forKey: .favouriteSessions)) ?? []
        favouritesOnly = (try? container.decodeIfPresent(Bool.self, forKey: .favouritesOnly)) ?? false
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
    }

    /// True when there is nothing to keep.
    package var isEmpty: Bool {
        setupCommand == nil && teardownCommand == nil && fullSetupCommand == nil && copyPaths == nil && syncPaths == nil
            && removedPresets.isEmpty && pendingCommands == nil && pendingLines.isEmpty
            && !commandsCheckScripts && !workspaceSetupAnswered && approvedCommands.isEmpty
            && skippedCommands.isEmpty && workspaceNames.isEmpty && favouriteSessions.isEmpty && !favouritesOnly
            && lastBranchType == nil && !hideSharedDatabaseWarning && flow == nil && !languageServersAllowed
            && favouriteBranches.isEmpty && unstarredBranches.isEmpty && !drakkarFolderKeptLocal
    }
}

/// A group of projects on Welcome.
package struct ProjectGroup: Sendable, Hashable, Codable {
    package var name: String
    package var isCollapsed: Bool

    package init(name: String, isCollapsed: Bool = false) {
        self.name = name
        self.isCollapsed = isCollapsed
    }
}

/// A window frame in screen coordinates, in points.
package struct WindowFrame: Sendable, Hashable, Codable {
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double

    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// A window with its project tabs.
package struct WindowLayout: Sendable, Hashable, Codable {
    package var frame: WindowFrame?
    /// Project tabs in the title bar, left to right.
    package var projects: [ProjectLayout]
    /// Root of the selected project tab.
    package var selectedProject: URL?

    private enum CodingKeys: String, CodingKey {
        case frame, projects, selectedProject
    }

    package init(frame: WindowFrame? = nil, projects: [ProjectLayout] = [], selectedProject: URL? = nil) {
        self.frame = frame
        self.projects = projects
        self.selectedProject = selectedProject
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        frame = try? container.decodeIfPresent(WindowFrame.self, forKey: .frame)
        projects = try container.decodeEach(ProjectLayout.self, forKey: .projects)
        selectedProject = try? container.decodeIfPresent(URL.self, forKey: .selectedProject)
    }
}

/// An open project: its workspaces with their tabs, the mode it showed and where Review stood.
package struct ProjectLayout: Sendable, Hashable, Codable {
    package var root: URL
    package var workspaces: [WorkspaceLayout]
    /// Path of the workspace shown in the window.
    package var selectedWorkspace: URL?
    /// The mode the window showed, such as `review`; `nil` or a name this Drakkar does not know
    /// opens Workspaces.
    package var mode: String?
    /// The copy and file the Review mode showed.
    package var review: ReviewPosition?
    /// Width the Backlog's task card was dragged to, in points; `nil` for the default.
    package var backlogCardWidth: Double?

    private enum CodingKeys: String, CodingKey {
        case root, workspaces, selectedWorkspace, mode, review, backlogCardWidth
    }

    package init(
        root: URL,
        workspaces: [WorkspaceLayout] = [],
        selectedWorkspace: URL? = nil,
        mode: String? = nil,
        review: ReviewPosition? = nil,
        backlogCardWidth: Double? = nil
    ) {
        self.root = root
        self.workspaces = workspaces
        self.selectedWorkspace = selectedWorkspace
        self.mode = mode
        self.review = review
        self.backlogCardWidth = backlogCardWidth
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        root = try container.decode(URL.self, forKey: .root)
        workspaces = try container.decodeEach(WorkspaceLayout.self, forKey: .workspaces)
        selectedWorkspace = try container.decodeIfPresent(URL.self, forKey: .selectedWorkspace)
        // Where the window stood is a convenience: a value this Drakkar cannot read opens
        // Workspaces rather than losing the project's tabs.
        mode = try? container.decodeIfPresent(String.self, forKey: .mode)
        review = try? container.decodeIfPresent(ReviewPosition.self, forKey: .review)
        backlogCardWidth = try? container.decodeIfPresent(Double.self, forKey: .backlogCardWidth)
    }
}

/// What the Review mode of a project shows: a working copy and its selected file.
package struct ReviewPosition: Sendable, Hashable, Codable {
    /// Root of the copy: the project's own checkout or a workspace.
    package var target: URL
    /// The selected file relative to the copy's root.
    package var file: String?

    package init(target: URL, file: String? = nil) {
        self.target = target
        self.file = file
    }
}

/// The tabs open in one workspace.
package struct WorkspaceLayout: Sendable, Hashable, Codable {
    package var path: URL
    package var tabs: [TabLayout]
    /// Index of the selected tab in `tabs`.
    package var selectedTab: Int?

    private enum CodingKeys: String, CodingKey {
        case path, tabs, selectedTab
    }

    package init(path: URL, tabs: [TabLayout] = [], selectedTab: Int? = nil) {
        self.path = path
        self.tabs = tabs
        self.selectedTab = selectedTab
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(URL.self, forKey: .path)
        let saved = try container.decode([Lossy<TabLayout>].self, forKey: .tabs)
        tabs = saved.compactMap(\.value)
        // A dropped tab shifts the ones after it; the selection follows its tab or falls back.
        let selected = try? container.decodeIfPresent(Int.self, forKey: .selectedTab)
        selectedTab = selected.flatMap { index in
            guard saved.indices.contains(index), saved[index].value != nil else { return nil }
            return saved[..<index].count { $0.value != nil }
        }
    }
}

/// A tab and the panes it is split into.
package struct TabLayout: Sendable, Hashable, Codable {
    /// Title the user gave the tab, `nil` for the automatic one.
    package var title: String?
    package var content: PaneLayout
    /// True for a tab closed with Keep running: it comes back out of the strip, its row in the sidebar.
    /// `nil` rather than false, so a tab in the strip is saved as before.
    package var inBackground: Bool?

    package init(title: String? = nil, content: PaneLayout, inBackground: Bool? = nil) {
        self.title = title
        self.content = content
        self.inBackground = inBackground
    }
}

/// A pane, or two-way split of panes, as `SplitView` tiles them.
package indirect enum PaneLayout: Sendable, Hashable, Codable {
    case pane(PaneState)
    case split(SplitLayout)

    private enum CodingKeys: String, CodingKey {
        case pane, split
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let pane = try container.decodeIfPresent(PaneState.self, forKey: .pane) {
            self = .pane(pane)
        } else {
            self = .split(try container.decode(SplitLayout.self, forKey: .split))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let pane): try container.encode(pane, forKey: .pane)
        case .split(let split): try container.encode(split, forKey: .split)
        }
    }

    /// Every pane, top-left to bottom-right.
    package var panes: [PaneState] {
        switch self {
        case .pane(let pane): [pane]
        case .split(let split): split.first.panes + split.second.panes
        }
    }
}

/// Two panes side by side or stacked.
package struct SplitLayout: Sendable, Hashable, Codable {
    /// How the two halves sit.
    package enum Axis: String, Sendable, Hashable, Codable {
        /// Side by side, `first` on the left.
        case sideBySide
        /// Stacked, `first` on top.
        case stacked
    }

    package var axis: Axis
    /// Share of the space `first` takes, from 0 to 1.
    package var ratio: Double
    package var first: PaneLayout
    package var second: PaneLayout

    package init(axis: Axis, ratio: Double = 0.5, first: PaneLayout, second: PaneLayout) {
        self.axis = axis
        self.ratio = ratio
        self.first = first
        self.second = second
    }
}

/// What a pane runs, enough to start it again.
package struct PaneState: Sendable, Hashable, Codable {
    package var kind: AgentKind
    /// Working directory of the pane.
    package var directory: URL
    /// Claude Code session to resume, `nil` for a shell or a session that never started.
    package var sessionID: String?
    /// When the pane last did something, for the age of its tab on Welcome; `nil` when unknown.
    package var lastActivity: Date?

    package init(kind: AgentKind, directory: URL, sessionID: String? = nil, lastActivity: Date? = nil) {
        self.kind = kind
        self.directory = directory
        self.sessionID = sessionID
        self.lastActivity = lastActivity
    }
}
