import DrakkarCore
import DrakkarModel
import Foundation

/// What Drakkar restores on the next launch: Welcome, windows, tabs, splits and agent sessions.
package struct AppState: Sendable, Hashable, Codable {
    /// Projects listed on Welcome, in order; `Project.group` puts a project in a group.
    package var projects: [Project]
    /// Welcome groups in display order, empty ones included.
    package var groups: [ProjectGroup]
    /// Open windows, front to back.
    package var windows: [WindowLayout]
    /// Tabs of projects that are not open in a window; they come back when the project opens.
    package var closedProjects: [ProjectLayout]
    /// Sizes the user dragged the sidebar, the Git log and the resizable dialogs to, shared by every window.
    package var panels: PanelSizes
    /// The tabs and sessions of Scratch; `nil` before its first.
    package var scratch: ScratchState?
    /// Projects moved to the Trash whose purge has not run yet: it runs at their time, on a later launch if need be.
    ///
    /// Added without a new version: an older Drakkar drops them, and their folders stay where they are.
    package var trashedProjects: [TrashedProjectRecord]

    private enum CodingKeys: String, CodingKey {
        case projects, groups, windows, closedProjects, panels, scratch, trashedProjects
    }

    package init(
        projects: [Project] = [],
        groups: [ProjectGroup] = [],
        windows: [WindowLayout] = [],
        closedProjects: [ProjectLayout] = [],
        panels: PanelSizes = PanelSizes(),
        scratch: ScratchState? = nil,
        trashedProjects: [TrashedProjectRecord] = []
    ) {
        self.projects = projects
        self.groups = groups
        self.windows = windows
        self.closedProjects = closedProjects
        self.panels = panels
        self.scratch = scratch
        self.trashedProjects = trashedProjects
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projects = try container.decodeEach(Project.self, forKey: .projects)
        groups = try container.decodeEach(ProjectGroup.self, forKey: .groups)
        windows = try container.decodeEach(WindowLayout.self, forKey: .windows)
        closedProjects = try container.decodeEachIfPresent(ProjectLayout.self, forKey: .closedProjects) ?? []
        // Only sizes: a value this Drakkar cannot read falls back to the defaults rather than
        // failing the whole file and losing the windows.
        panels = (try? container.decodeIfPresent(PanelSizes.self, forKey: .panels)) ?? PanelSizes()
        // Only the list of its sessions: their transcripts stay with the agent.
        scratch = (try? container.decodeIfPresent(ScratchState.self, forKey: .scratch)) ?? nil
        trashedProjects = try container.decodeEachIfPresent(TrashedProjectRecord.self, forKey: .trashedProjects) ?? []
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(projects, forKey: .projects)
        try container.encode(groups, forKey: .groups)
        try container.encode(windows, forKey: .windows)
        try container.encode(closedProjects, forKey: .closedProjects)
        try container.encode(panels, forKey: .panels)
        try container.encodeIfPresent(scratch, forKey: .scratch)
        // Written only while a purge waits: the file reads as before the Trash otherwise.
        if !trashedProjects.isEmpty { try container.encode(trashedProjects, forKey: .trashedProjects) }
    }
}

package struct ScratchState: Sendable, Hashable, Codable {
    package var tabs: [ScratchTabRecord]
    package var activeTab: UUID?
    /// Every session the agents ran, newest first; a resumed session must start in its folder.
    package var sessions: [ScratchSessionRecord]
    /// The machine of the agent tab opened last, where a window without tabs starts its next one; `nil` for this Mac.
    package var lastMachine: HostID?

    private enum CodingKeys: String, CodingKey {
        case tabs, activeTab, sessions, lastMachine
    }

    package init(
        tabs: [ScratchTabRecord] = [],
        activeTab: UUID? = nil,
        sessions: [ScratchSessionRecord] = [],
        lastMachine: HostID? = nil
    ) {
        self.tabs = tabs
        self.activeTab = activeTab
        self.sessions = sessions
        self.lastMachine = lastMachine
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tabs = try container.decodeEach(ScratchTabRecord.self, forKey: .tabs)
        activeTab = try? container.decodeIfPresent(UUID.self, forKey: .activeTab)
        sessions = try container.decodeEach(ScratchSessionRecord.self, forKey: .sessions)
        lastMachine = try? container.decodeIfPresent(HostID.self, forKey: .lastMachine)
    }
}

package struct ScratchTabRecord: Sendable, Hashable, Codable, Identifiable {
    /// The tab's own id, which a macOS banner of an earlier run names.
    package var id: UUID
    package var kind: ScratchTabKind
    /// The agent of an agent's tab; `nil` for a shell and in what a Drakkar with one agent wrote.
    package var agent: AgentKind?
    /// The session of an agent's tab; `nil` before its first and for a shell.
    package var session: String?
    /// The folder its program started in; `nil` before it did.
    package var folder: URL?
    /// The machine it runs on; `nil` for this Mac.
    package var machine: HostID?
    package var name: String?
    /// What its session was called when Drakkar last quit.
    package var sessionTitle: String?

    package init(
        id: UUID,
        kind: ScratchTabKind,
        agent: AgentKind? = nil,
        session: String? = nil,
        folder: URL? = nil,
        machine: HostID? = nil,
        name: String? = nil,
        sessionTitle: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.agent = agent
        self.session = session
        self.folder = folder
        self.machine = machine
        self.name = name
        self.sessionTitle = sessionTitle
    }
}

/// A session of the Scratch agent and the folder it runs in.
package struct ScratchSessionRecord: Sendable, Hashable, Codable {
    package var id: String
    package var agent: AgentKind
    package var folder: URL
    /// The machine the session ran on, where it resumes; `nil` for this Mac.
    package var machine: HostID?
    /// What the history last read of a server's session, which it shows while the server does not answer; `nil`
    /// for this Mac's, and before it was read.
    ///
    /// Added without a new version: an older Drakkar drops it.
    package var known: ScratchSessionTitle?

    package init(
        id: String,
        agent: AgentKind,
        folder: URL,
        machine: HostID? = nil,
        known: ScratchSessionTitle? = nil
    ) {
        self.id = id
        self.agent = agent
        self.folder = folder
        self.machine = machine
        self.known = known
    }

    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        // swiftlint:disable:next default_agent_fallback - saved before the record had an agent
        agent = try values.decodeIfPresent(AgentKind.self, forKey: .agent) ?? .impliedAgent
        folder = try values.decode(URL.self, forKey: .folder)
        machine = try values.decodeIfPresent(HostID.self, forKey: .machine)
        known = try values.decodeIfPresent(ScratchSessionTitle.self, forKey: .known)
    }
}

/// A session's title and when it was last written, as its machine's history last told them.
package struct ScratchSessionTitle: Sendable, Hashable, Codable {
    package var title: String
    package var date: Date

    package init(title: String, date: Date) {
        self.title = title
        self.date = date
    }
}

/// Sizes the user dragged the window's panels and dialogs to; `nil` keeps the default size.
package struct PanelSizes: Sendable, Hashable, Codable {
    /// Width of the sidebar in points, one width in every mode so it does not jump.
    package var sidebarWidth: Double?
    /// Width of the Files panel right of the Workspaces work area in points, its own apart from the sidebar's.
    package var filesPanelWidth: Double?
    /// Width of the right column while it holds the Ask panel, in points.
    package var askPanelWidth: Double?
    /// Width of the right column while it holds the Changes panel alone, in points.
    package var changesPanelWidth: Double?
    /// Share of the right column's height the Changes panel takes above Ask, from 0 to 1.
    package var changesPanelShare: Double?
    /// Height of the Git log panel in points.
    package var gitLogHeight: Double?
    /// Width of the branches column of the Git log panel in points.
    package var gitTreeWidth: Double?
    /// True while the user keeps the branches column of the Git log panel hidden; showing it brings back its width.
    package var gitTreeHidden: Bool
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
    package var scratchWindow: ScratchWindowSavedFrame?

    // A `reviewFilesWidth` in older files sizes no column and is ignored when read.
    private enum CodingKeys: String, CodingKey {
        case sidebarWidth, filesPanelWidth, askPanelWidth, changesPanelWidth, changesPanelShare
        case gitLogHeight, gitTreeWidth, gitTreeHidden, gitDetailsWidth, gitCommitFilesShare
        case pushCommitsWidth
        case sessionPromptsWidth, dialogs, scratchWindow
    }

    package init(
        sidebarWidth: Double? = nil,
        filesPanelWidth: Double? = nil,
        askPanelWidth: Double? = nil,
        changesPanelWidth: Double? = nil,
        changesPanelShare: Double? = nil,
        gitLogHeight: Double? = nil,
        gitTreeWidth: Double? = nil,
        gitTreeHidden: Bool = false,
        gitDetailsWidth: Double? = nil,
        gitCommitFilesShare: Double? = nil,
        pushCommitsWidth: Double? = nil,
        sessionPromptsWidth: Double? = nil,
        dialogs: [String: DialogSize] = [:],
        scratchWindow: ScratchWindowSavedFrame? = nil
    ) {
        self.sidebarWidth = sidebarWidth
        self.filesPanelWidth = filesPanelWidth
        self.askPanelWidth = askPanelWidth
        self.changesPanelWidth = changesPanelWidth
        self.changesPanelShare = changesPanelShare
        self.gitLogHeight = gitLogHeight
        self.gitTreeWidth = gitTreeWidth
        self.gitTreeHidden = gitTreeHidden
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
        filesPanelWidth = try? container.decodeIfPresent(Double.self, forKey: .filesPanelWidth)
        askPanelWidth = try? container.decodeIfPresent(Double.self, forKey: .askPanelWidth)
        changesPanelWidth = try? container.decodeIfPresent(Double.self, forKey: .changesPanelWidth)
        changesPanelShare = try? container.decodeIfPresent(Double.self, forKey: .changesPanelShare)
        gitLogHeight = try? container.decodeIfPresent(Double.self, forKey: .gitLogHeight)
        gitTreeWidth = try? container.decodeIfPresent(Double.self, forKey: .gitTreeWidth)
        gitTreeHidden = (try? container.decodeIfPresent(Bool.self, forKey: .gitTreeHidden)) == true
        gitDetailsWidth = try? container.decodeIfPresent(Double.self, forKey: .gitDetailsWidth)
        gitCommitFilesShare = try? container.decodeIfPresent(Double.self, forKey: .gitCommitFilesShare)
        pushCommitsWidth = try? container.decodeIfPresent(Double.self, forKey: .pushCommitsWidth)
        sessionPromptsWidth = try? container.decodeIfPresent(Double.self, forKey: .sessionPromptsWidth)
        let dialogs = try? container.decodeIfPresent([String: ReadableSize].self, forKey: .dialogs)
        self.dialogs = (dialogs ?? nil)?.compactMapValues(\.size) ?? [:]
        scratchWindow = try? container.decodeIfPresent(ScratchWindowSavedFrame.self, forKey: .scratchWindow)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(sidebarWidth, forKey: .sidebarWidth)
        try container.encodeIfPresent(filesPanelWidth, forKey: .filesPanelWidth)
        try container.encodeIfPresent(askPanelWidth, forKey: .askPanelWidth)
        try container.encodeIfPresent(changesPanelWidth, forKey: .changesPanelWidth)
        try container.encodeIfPresent(changesPanelShare, forKey: .changesPanelShare)
        try container.encodeIfPresent(gitLogHeight, forKey: .gitLogHeight)
        try container.encodeIfPresent(gitTreeWidth, forKey: .gitTreeWidth)
        // Written only when hidden, as the sizes only when dragged: a file of the default reads as before.
        if gitTreeHidden { try container.encode(true, forKey: .gitTreeHidden) }
        try container.encodeIfPresent(gitDetailsWidth, forKey: .gitDetailsWidth)
        try container.encodeIfPresent(gitCommitFilesShare, forKey: .gitCommitFilesShare)
        try container.encodeIfPresent(pushCommitsWidth, forKey: .pushCommitsWidth)
        try container.encodeIfPresent(sessionPromptsWidth, forKey: .sessionPromptsWidth)
        try container.encode(dialogs, forKey: .dialogs)
        try container.encodeIfPresent(scratchWindow, forKey: .scratchWindow)
    }

    /// A dialog's size, or `nil` when this Drakkar cannot read it: one bad size costs only its dialog.
    private struct ReadableSize: Decodable {
        let size: DialogSize?

        init(from decoder: any Decoder) throws {
            size = try? DialogSize(from: decoder)
        }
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

/// An open project: its workspaces with their tabs, the mode and the panels it showed.
package struct ProjectLayout: Sendable, Hashable, Codable {
    package var root: URL
    package var workspaces: [WorkspaceLayout]
    /// Path of the workspace shown in the window.
    package var selectedWorkspace: URL?
    /// The mode the window showed, such as `backlog`; `nil` or a name this Drakkar does not know
    /// opens Workspaces.
    package var mode: String?
    /// The panels of the right column that were open, `changes` and `ask`; `nil` for none.
    package var rightPanels: [String]?
    /// The copy the Changes panel showed.
    package var review: ReviewPosition?
    /// Width the Backlog's task card was dragged to, in points; `nil` for the default.
    package var backlogCardWidth: Double?
    /// The tabs open in the project's places on servers; `nil` for none.
    package var places: [PlaceLayout]?
    /// The host id of the server whose place the project's tab showed; `nil` for this Mac's.
    package var shownPlace: String?
    /// The tabs of diffs, in the strip's order; `nil` for none.
    package var diffs: [DiffTabLayout]?
    /// Index in `diffs` of the tab the window showed; `nil` when it showed another.
    package var selectedDiff: Int?
    package var awaitedAgents: [AwaitedAgentRecord]?

    package var bringsBack: Bool { !workspaces.isEmpty || awaitedAgents?.isEmpty == false }

    private enum CodingKeys: String, CodingKey {
        case root, workspaces, selectedWorkspace, mode, rightPanels, review, backlogCardWidth, places, shownPlace
        case diffs, selectedDiff, awaitedAgents
    }

    package init(
        root: URL,
        workspaces: [WorkspaceLayout] = [],
        selectedWorkspace: URL? = nil,
        mode: String? = nil,
        rightPanels: [String]? = nil,
        review: ReviewPosition? = nil,
        backlogCardWidth: Double? = nil,
        places: [PlaceLayout]? = nil,
        shownPlace: String? = nil,
        diffs: [DiffTabLayout]? = nil,
        selectedDiff: Int? = nil,
        awaitedAgents: [AwaitedAgentRecord]? = nil
    ) {
        self.awaitedAgents = awaitedAgents
        self.root = root
        self.workspaces = workspaces
        self.selectedWorkspace = selectedWorkspace
        self.mode = mode
        self.rightPanels = rightPanels
        self.review = review
        self.backlogCardWidth = backlogCardWidth
        self.places = places
        self.shownPlace = shownPlace
        self.diffs = diffs
        self.selectedDiff = selectedDiff
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        root = try container.decode(URL.self, forKey: .root)
        workspaces = try container.decodeEach(WorkspaceLayout.self, forKey: .workspaces)
        selectedWorkspace = try container.decodeIfPresent(URL.self, forKey: .selectedWorkspace)
        // Where the window stood is a convenience: a value this Drakkar cannot read opens
        // Workspaces rather than losing the project's tabs.
        mode = try? container.decodeIfPresent(String.self, forKey: .mode)
        rightPanels = try? container.decodeIfPresent([String].self, forKey: .rightPanels)
        review = try? container.decodeIfPresent(ReviewPosition.self, forKey: .review)
        backlogCardWidth = try? container.decodeIfPresent(Double.self, forKey: .backlogCardWidth)
        // The servers' tabs come back when they can: a place this Drakkar cannot read leaves this Mac's as they are.
        places = (try? container.decodeIfPresent([Lossy<PlaceLayout>].self, forKey: .places))?.compactMap(\.value)
        shownPlace = try? container.decodeIfPresent(String.self, forKey: .shownPlace)
        let saved = try? container.decodeIfPresent([Lossy<DiffTabLayout>].self, forKey: .diffs)
        (diffs, selectedDiff) = DiffTabLayout.readable(
            saved,
            selected: try? container.decodeIfPresent(Int.self, forKey: .selectedDiff)
        )
        awaitedAgents = (try? container.decodeIfPresent([Lossy<AwaitedAgentRecord>].self, forKey: .awaitedAgents))?
            .compactMap(\.value)
    }
}

/// A tab of a file of a commit: its diff at that commit, as the Git log opened it.
package struct CommitDiffLayout: Sendable, Hashable, Codable {
    /// The commit's whole hash.
    package var hash: String
    /// The file's path in the commit's repository.
    package var path: String
    /// The parent of a merge commit the diff is against; `nil` for its first parent.
    package var parent: String?
    /// The project of a folder of several repositories the commit is from; `nil` in a single repository.
    package var project: String?
    /// The commit's subject, for the tab's tooltip.
    package var subject: String

    package init(hash: String, path: String, parent: String? = nil, project: String? = nil, subject: String) {
        self.hash = hash
        self.path = path
        self.parent = parent
        self.project = project
        self.subject = subject
    }
}

/// A tab of a diff: of a changed file of a working copy, or of a file of a commit.
package struct DiffTabLayout: Sendable, Hashable, Codable {
    /// What the tab shows.
    package enum Content: Sendable, Hashable {
        /// The changes of the file at `path` of the copy whose root is `copy`.
        case changes(copy: URL, path: String)
        case commit(CommitDiffLayout)
    }

    package var content: Content
    /// The copy the tab was opened from, whose row the sidebar selects with it.
    package var openedFrom: URL?
    /// True for the one tab the next file opens in.
    package var isPreview: Bool

    private enum CodingKeys: String, CodingKey {
        case copy, path, commit, openedFrom, preview
    }

    package init(_ content: Content, openedFrom: URL? = nil, isPreview: Bool = false) {
        self.content = content
        self.openedFrom = openedFrom
        self.isPreview = isPreview
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let commit = try container.decodeIfPresent(CommitDiffLayout.self, forKey: .commit) {
            content = .commit(commit)
        } else {
            content = .changes(
                copy: try container.decode(URL.self, forKey: .copy),
                path: try container.decode(String.self, forKey: .path)
            )
        }
        openedFrom = try? container.decodeIfPresent(URL.self, forKey: .openedFrom)
        isPreview = (try? container.decodeIfPresent(Bool.self, forKey: .preview)) == true
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch content {
        case .changes(let copy, let path):
            try container.encode(copy, forKey: .copy)
            try container.encode(path, forKey: .path)
        case .commit(let commit):
            try container.encode(commit, forKey: .commit)
        }
        try container.encodeIfPresent(openedFrom, forKey: .openedFrom)
        if isPreview { try container.encode(true, forKey: .preview) }
    }

    /// The saved tabs this Drakkar can read and the index of the selected one among them.
    ///
    /// A tab this Drakkar cannot read is left out; the selection follows its tab or falls back.
    static func readable(_ saved: [Lossy<Self>]?, selected: Int?) -> (tabs: [Self]?, selected: Int?) {
        let index = selected.flatMap { index -> Int? in
            guard let saved, saved.indices.contains(index), saved[index].value != nil else { return nil }
            return saved[..<index].count { $0.value != nil }
        }
        return (saved?.compactMap(\.value), index)
    }
}

/// The tabs open in a project's place on a server.
package struct PlaceLayout: Sendable, Hashable, Codable {
    /// The server's host id.
    package var hostId: String
    /// The place's main checkout on the server.
    package var root: URL
    package var workspaces: [WorkspaceLayout]
    /// The place's tabs of diffs, in the strip's order; `nil` for none.
    package var diffs: [DiffTabLayout]?
    /// Index in `diffs` of the tab the place showed; `nil` when it showed another.
    package var selectedDiff: Int?
    package var awaitedAgents: [AwaitedAgentRecord]?

    private enum CodingKeys: String, CodingKey {
        case hostId = "hostID"
        case root, workspaces, diffs, selectedDiff, awaitedAgents
    }

    package init(
        hostId: String,
        root: URL,
        workspaces: [WorkspaceLayout],
        diffs: [DiffTabLayout]? = nil,
        selectedDiff: Int? = nil,
        awaitedAgents: [AwaitedAgentRecord]? = nil
    ) {
        self.awaitedAgents = awaitedAgents
        self.hostId = hostId
        self.root = root
        self.workspaces = workspaces
        self.diffs = diffs
        self.selectedDiff = selectedDiff
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hostId = try container.decode(String.self, forKey: .hostId)
        root = try container.decode(URL.self, forKey: .root)
        workspaces = try container.decode([WorkspaceLayout].self, forKey: .workspaces)
        let saved = try? container.decodeIfPresent([Lossy<DiffTabLayout>].self, forKey: .diffs)
        (diffs, selectedDiff) = DiffTabLayout.readable(
            saved,
            selected: try? container.decodeIfPresent(Int.self, forKey: .selectedDiff)
        )
        awaitedAgents = (try? container.decodeIfPresent([Lossy<AwaitedAgentRecord>].self, forKey: .awaitedAgents))?
            .compactMap(\.value)
    }
}

/// The agent of a new workspace that has not started, with the task it starts with: the workspace's setup runs, asks or
/// failed.
package struct AwaitedAgentRecord: Sendable, Hashable, Codable {
    package var workspace: URL
    package var agent: AgentKind
    package var model: String?
    package var prompt: String
    package var title: String
    /// The paired device that last set it going, `nil` for the user at this Mac or an agent.
    package var device: String?

    package init(
        workspace: URL,
        agent: AgentKind,
        model: String?,
        prompt: String,
        title: String,
        device: String? = nil
    ) {
        self.workspace = workspace
        self.agent = agent
        self.model = model
        self.prompt = prompt
        self.title = title
        self.device = device
    }
}

/// What the Changes panel of a project shows.
package struct ReviewPosition: Sendable, Hashable, Codable {
    /// Root of the copy: the project's own checkout or a workspace.
    package var target: URL

    package init(target: URL) {
        self.target = target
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
    /// The pane's id, which the agent of a server's session reports with; `nil` for a pane of this Mac.
    package var agentID: String?
    /// The session on the server the pane's agent runs in, which goes on while Drakkar is closed; `nil` for a pane of
    /// this Mac and a shell, whose session ends at quit.
    package var serverSession: String?
    /// What the session was called, which its tab shows until the session tells it again; `nil` for a shell and an
    /// agent without a name yet.
    package var sessionName: String?

    package init(
        kind: AgentKind,
        directory: URL,
        sessionID: String? = nil,
        lastActivity: Date? = nil,
        agentID: String? = nil,
        serverSession: String? = nil
    ) {
        self.kind = kind
        self.directory = directory
        self.sessionID = sessionID
        self.lastActivity = lastActivity
        self.agentID = agentID
        self.serverSession = serverSession
    }
}
