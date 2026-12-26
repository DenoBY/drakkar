import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// A tab listed under a project on Welcome: live from an open project, or saved from a closed one.
package struct WelcomeTab: Sendable, Hashable {
    package var name: String
    package var kind: AgentKind
    /// Live status; a saved tab is idle.
    package var status: AgentStatus
    package var panes: Int
    /// What happens in it: `needs you · Bash`, `resumes its session`.
    package var activity: String
    /// When one of its panes last did something, `nil` when unknown.
    package var lastActivity: Date?
}

/// A project row on Welcome.
package struct WelcomeProjectRow: Sendable, Hashable {
    package var root: URL
    package var name: String
    /// The path with `~` for the home folder.
    package var path: String
    package var group: String?
    /// One or two letters on the coloured tile.
    package var initials: String
    /// Index into the tile palette, stable for a path.
    package var tint: Int
    package var needsYou: Int
    package var working: Int
    package var tabs: [WelcomeTab]
    /// Last agent activity in the folder, `nil` when unknown.
    package var lastActivity: Date?
    package var isExpanded: Bool
    /// True while the project is open in a window.
    package var isOpen: Bool
    /// True while its name is being edited in place.
    package var isRenaming: Bool

    /// The line above the tab list.
    package var restoreNote: String {
        if isOpen { return "Open in a window" }
        return tabs.isEmpty ? "No saved tabs" : "Opens with the tabs it had when you closed it"
    }
}

/// A group header on Welcome.
package struct WelcomeGroupRow: Sendable, Hashable {
    package var name: String
    package var projects: Int
    package var isCollapsed: Bool
    package var isRenaming: Bool
}

/// One row of the Welcome list, top to bottom.
package enum WelcomeRow: Sendable, Hashable {
    case group(WelcomeGroupRow)
    /// The name field of a group being created, with its project count.
    case newGroup(projects: Int)
    case project(WelcomeProjectRow)
}

/// What a new group is made for: a project from its Move to group menu, or nothing yet.
package enum NewGroupTarget: Sendable, Hashable {
    case project(URL)
    case empty
}

/// What the first run knows of the agents it can start.
package enum FirstRunAgents: Sendable, Hashable {
    /// Not looked for yet.
    case unknown
    /// None is installed: the first step is to install one.
    case missing
    /// The installed ones, the main one first.
    case installed([AgentKind])
}

/// Welcome and the first run: the project list with groups, folders the agents worked in, their programs.
@Observable
package final class WelcomeStore {
    /// True once the folders were looked for.
    package private(set) var hasScanned = false
    /// Text in the search field.
    package var query = ""
    /// A group being created, its name field shown in the list.
    package private(set) var newGroup: NewGroupTarget?
    /// The project whose name is a field.
    package private(set) var renamingProject: URL?
    /// The group whose name is a field.
    package private(set) var renamingGroup: String?
    @ObservationIgnored let app: any WelcomeApp
    @ObservationIgnored private let finder: any AgentProjectFinder
    @ObservationIgnored private let home: String
    private var expanded: Set<String> = []
    private var activity: [String: Date] = [:]
    private var scanned: [AgentProject] = []

    /// The first run lists this many folders the agents worked in.
    package static let foundLimit = 5
    /// Number of tile colours the UI has.
    package static let tintCount = 8

    /// Creates the store; ``refresh()`` fills it.
    package init(
        app: AppStore,
        finder: any AgentProjectFinder,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.app = app
        self.finder = finder
        self.home = PathKey.normalized(home)
    }

    /// True when the list is empty: the first run shows instead.
    package var isFirstRun: Bool {
        app.knownProjects.all.isEmpty
    }

    /// The agents the first run speaks of, known once each was looked for.
    package var firstRunAgents: FirstRunAgents {
        let programs = app.agentPrograms
        guard AgentKind.offered.allSatisfy({ programs.checks[$0] != nil }) else { return .unknown }
        return programs.installed.isEmpty ? .missing : .installed(programs.installed)
    }

    /// The path the user chose for the agent, when no program is there; `nil` for one looked up in `PATH`.
    package func wrongPath(of kind: AgentKind) -> String? {
        guard case .unready(.notFound(let configured, _)) = app.agentPrograms.checks[kind] else { return nil }
        return configured
    }

    /// Looks for the folders the agents worked in and for their programs again.
    package func refresh() async {
        await findFolders()
        await app.agentPrograms.refresh(.start)
        await settleMainAgent()
    }

    /// Looks for the folders the agents worked in.
    package func findFolders() async {
        let projects = await finder.projects()
        activity = Dictionary(projects.map { (PathKey.normalized($0.folder), $0.lastActivity) }) { first, _ in first }
        scanned = projects
        hasScanned = true
    }

    /// Looks again for the agents not found before: one may have been installed while another app was in front.
    package func lookForMissingAgents() async {
        await app.agentPrograms.refreshMissing()
        await settleMainAgent()
    }

    /// Uses the program the user picked for `kind`.
    package func useAgent(_ kind: AgentKind, at path: String) async {
        await app.useAgent(kind, at: path)
        await settleMainAgent()
    }

    /// Saves the main agent of a first run by the sessions found; before they are, nothing tells which it is.
    private func settleMainAgent() async {
        guard hasScanned, isFirstRun else { return }
        var latest: [AgentKind: Date] = [:]
        for work in scanned.flatMap(\.work) {
            latest[work.agent] = max(latest[work.agent] ?? .distantPast, work.lastActivity)
        }
        await app.agentPrograms.settleMainAgent(lastActivity: latest)
    }

    /// Folders found in the agents' sessions that are not in the list yet, newest first.
    package var found: [AgentProject] {
        let scratchFolder = PathKey.normalized(app.scratchDefaultFolder)
        return scanned.filter { candidate in
            let key = PathKey.normalized(candidate.folder)
            // Home, the root and Scratch's own folder are where an agent runs for quick questions, not projects.
            return key != home && key != "/" && key != scratchFolder
                && app.knownProjects.knownProject(at: candidate.folder) == nil
        }
    }

    /// The first folders the installed agents worked in, with their sessions alone, for the first run.
    package var firstRunFound: [AgentProject] {
        guard case .installed(let agents) = firstRunAgents else { return [] }
        let own = found.compactMap { $0.only(agents) }.sorted { $0.lastActivity > $1.lastActivity }
        return Array(own.prefix(Self.foundLimit))
    }

    // MARK: - Opening

    /// Opens a project or found folder in a window.
    package func open(_ folder: URL) async {
        // A project that lives only on a server opens there, as its server last told it while it does not answer.
        if app.knownProjects.serverOnlyHost(ofProjectAt: folder) != nil {
            if case .failure(let refusal) = app.placesOfWelcome.openListedOnServer(folder, in: nil) {
                tell(Self.words(of: refusal, folder))
            }
            return
        }
        guard await app.folderExists(folder) else {
            tell(Self.goneNotice(folder))
            return
        }
        if let refusal = app.purgeRefusals.purgeRefusal(at: folder, on: nil) {
            tell(Self.words(of: refusal, folder))
            return
        }
        await app.open(folder, in: nil, focus: true)
    }

    /// The project at `folder` for its Workspace settings: the open one, else opened in a window.
    ///
    /// - Returns: `nil` when the folder is gone, or its project is being moved to the Trash; the notice says so, as
    ///   for Open.
    package func projectForSettings(_ folder: URL) async -> ProjectStore? {
        if let open = app.windowsOfWelcome.project(at: folder) { return open }
        if app.knownProjects.serverOnlyHost(ofProjectAt: folder) != nil {
            switch app.placesOfWelcome.openListedOnServer(folder, in: nil) {
            case .success(let store): return store
            case .failure(let refusal):
                tell(Self.words(of: refusal, folder))
                return nil
            }
        }
        guard await app.folderExists(folder) else {
            tell(Self.goneNotice(folder))
            return nil
        }
        if let refusal = app.purgeRefusals.purgeRefusal(at: folder, on: nil) {
            tell(Self.words(of: refusal, folder))
            return nil
        }
        return await app.open(folder, in: nil, focus: true)
    }

    /// Shows `message` in the Welcome window's stack: a reply to the user's own Open.
    private func tell(_ message: String) {
        app.noticeCenter.post(.welcome(message), category: nil, in: .welcome)
    }

    private static func goneNotice(_ folder: URL) -> String {
        "\(folder.lastPathComponent) is not on disk any more"
    }

    /// Why a project did not open: one that lives only on a server, or one being moved to the Trash.
    static func words(of refusal: ServerFolderRefusal, _ folder: URL) -> String {
        switch refusal {
        case .taken(let project): "\(folder.path(percentEncoded: false)) is already the folder of \(project)"
        case .notReached(let server): "Can't open \(folder.lastPathComponent): \(server) is offline"
        case .beingErased(let project, let server?): "\(project) is being deleted on \(server)"
        case .beingErased(let project, nil): "\(project) is being moved to the Trash"
        }
    }

    // MARK: - Rows

    /// The projects filed in group `name`, the ones a search hides included.
    package func projectCount(inGroup name: String) -> Int {
        app.knownProjects.all.count { $0.group == name }
    }

    /// The list top to bottom: groups with their projects, then the ungrouped projects, the last opened
    /// first in each.
    ///
    /// A search keeps the projects whose name or path matches and unfolds their groups.
    package var rows: [WelcomeRow] {
        let projects = app.knownProjects.all.lastOpenedFirst.map(projectRow)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let searching = !needle.isEmpty
        let visible =
            searching
            ? projects.filter {
                $0.name.localizedCaseInsensitiveContains(needle) || $0.path.localizedCaseInsensitiveContains(needle)
            } : projects
        var rows: [WelcomeRow] = []
        if !searching, let newGroup {
            let inside = visible.filter { project in
                if case .project(let root) = newGroup {
                    return PathKey.normalized(root) == PathKey.normalized(project.root)
                }
                return false
            }
            rows.append(.newGroup(projects: inside.count))
            rows += inside.map(WelcomeRow.project)
        }
        let moving = newGroupProject
        for name in app.knownProjects.groupNames {
            let inside = visible.filter { $0.group == name && PathKey.normalized($0.root) != moving }
            if searching, inside.isEmpty { continue }
            let collapsed = !searching && app.knownProjects.isGroupCollapsed(name)
            rows.append(
                .group(
                    WelcomeGroupRow(
                        name: name,
                        projects: inside.count,
                        isCollapsed: collapsed,
                        isRenaming: renamingGroup == name
                    )
                )
            )
            if !collapsed { rows += inside.map(WelcomeRow.project) }
        }
        rows += visible.filter { $0.group == nil && PathKey.normalized($0.root) != moving }.map(WelcomeRow.project)
        return rows
    }

    private var newGroupProject: String? {
        if case .project(let root) = newGroup { return PathKey.normalized(root) }
        return nil
    }

    func projectRow(_ project: Project) -> WelcomeProjectRow {
        let key = PathKey.normalized(project.root)
        let open = app.windowsOfWelcome.project(at: project.root)
        let tabs =
            open.map(Self.liveTabs) ?? app.knownProjects.savedLayout(for: project.root).map {
                Self.savedTabs($0, root: key)
            } ?? []
        return WelcomeProjectRow(
            root: project.root,
            name: project.name,
            path: shownPath(of: project),
            group: project.group,
            initials: Self.initials(of: project.name),
            tint: Self.tint(of: key),
            needsYou: tabs.count { $0.status == .needsYou },
            working: tabs.count { $0.status == .working },
            tabs: tabs,
            lastActivity: activity[key],
            isExpanded: expanded.contains(key),
            isOpen: open != nil,
            isRenaming: renamingProject.map(PathKey.normalized) == key
        )
    }

    /// The project's folder as its machine spells it, `~` for that machine's home: this Mac's, or the server's of a
    /// project that lives only there.
    func shownPath(of project: Project) -> String {
        guard let host = project.rootHost else { return displayPath(PathKey.normalized(project.root)) }
        return app.machines.shownPath(project.root, on: host)
    }

    /// `~/Projects/drakkar` for a folder in the home folder.
    package func displayPath(of folder: URL) -> String {
        displayPath(PathKey.normalized(folder))
    }

    /// `~/Projects/drakkar` for a path in the home folder.
    package func displayPath(_ path: String) -> String {
        PathKey.tilde(path, home: home)
    }

    private static func liveTabs(_ project: ProjectStore) -> [WelcomeTab] {
        project.orderedTabs.filter { $0.content == .panes }.map { tab in
            let panes = tab.orderedPanes
            let lead = tab.statusPane ?? panes.first
            let detail = lead?.activity ?? lead?.names.title ?? lead.map(\.terminalTitle) ?? ""
            let word = lead?.kind.isAgent == true ? lead?.statusWord ?? "" : ""
            return WelcomeTab(
                name: project.tabState.title(of: tab),
                kind: tab.primaryKind,
                status: tab.status,
                panes: panes.count,
                activity: [word, detail].filter { !$0.isEmpty }.joined(separator: " · "),
                lastActivity: panes.compactMap(\.lastActivity).max()
            )
        }
    }

    private static func savedTabs(_ layout: ProjectLayout, root: String) -> [WelcomeTab] {
        layout.workspaces.flatMap { workspace in
            workspace.tabs.map { tab in
                let panes = tab.content.panes
                let kind = panes.first?.kind ?? .shell
                let isMain = PathKey.normalized(workspace.path) == root
                let fallback = isMain ? kind.rawValue : workspace.path.lastPathComponent
                let resumes = panes.contains { $0.kind.isAgent && $0.sessionID != nil }
                return WelcomeTab(
                    name: tab.title ?? fallback,
                    kind: kind,
                    status: .idle,
                    panes: panes.count,
                    activity: resumes
                        ? "\(kind.displayName) resumes its session"
                        : (kind.isAgent ? "starts \(kind.displayName)" : "shell"),
                    lastActivity: panes.compactMap(\.lastActivity).max()
                )
            }
        }
    }

    /// Up to two letters from the words of `name`: `kitty-config` → `KC`.
    package static func initials(of name: String) -> String {
        let words = name.split { "-_ .".contains($0) }
        return String(words.compactMap(\.first).prefix(2)).uppercased()
    }

    /// A palette index that stays the same for a path across launches.
    package static func tint(of path: String) -> Int {
        let hash = path.utf8.reduce(UInt32(5381)) { ($0 &<< 5) &+ $0 &+ UInt32($1) }
        return Int(hash % UInt32(tintCount))
    }

    // MARK: - Editing the list

    /// Unfolds or folds a project row.
    package func toggleExpanded(_ root: URL) {
        let key = PathKey.normalized(root)
        if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
    }

    /// Unfolds or folds a group.
    package func toggleGroup(_ name: String) {
        app.knownProjects.setGroup(name, collapsed: !app.knownProjects.isGroupCollapsed(name))
    }

    /// Shows the name field of a new group, with `target` in it.
    package func beginNewGroup(_ target: NewGroupTarget) {
        cancelEditing()
        newGroup = target
    }

    /// Creates the group being named.
    package func commitNewGroup(_ name: String) {
        guard let target = newGroup else { return }
        newGroup = nil
        if case .project(let root) = target {
            app.knownProjects.addGroup(name, moving: root)
        } else {
            app.knownProjects.addGroup(name)
        }
    }

    /// Turns a project name into a field.
    package func beginRename(_ root: URL) {
        cancelEditing()
        renamingProject = root
    }

    /// Saves the new name of the project being renamed.
    package func commitRename(_ name: String) {
        guard let root = renamingProject else { return }
        renamingProject = nil
        app.knownProjects.renameKnownProject(root, to: name)
    }

    /// Turns a group name into a field.
    package func beginRenameGroup(_ name: String) {
        cancelEditing()
        renamingGroup = name
    }

    /// Saves the new name of the group being renamed; a taken name keeps the field open.
    ///
    /// - Returns: False when the name is empty or another group has it.
    @discardableResult
    package func commitRenameGroup(_ name: String) -> Bool {
        guard let group = renamingGroup else { return true }
        guard app.knownProjects.renameGroup(group, to: name) else { return false }
        renamingGroup = nil
        return true
    }

    /// Closes any name field without saving.
    package func cancelEditing() {
        newGroup = nil
        renamingProject = nil
        renamingGroup = nil
    }
}

@MainActor
protocol WelcomeApp: ProjectPurgesApp {
    var knownProjects: KnownProjects { get }
    var machines: MachineStore { get }
    var noticeCenter: NoticeCenter { get }
    var scratchDefaultFolder: URL { get }
    var windowsOfWelcome: any WelcomeWindows { get }
    var placesOfWelcome: any WelcomeServerPlaces { get }
    var agentPrograms: AgentPrograms { get }
    func useAgent(_ kind: AgentKind, at path: String) async
    func folderExists(_ url: URL) async -> Bool
    @discardableResult
    func open(_ folder: URL, in window: WindowModel?, focus: Bool) async -> ProjectStore?
}

extension AppStore: WelcomeApp {
    var windowsOfWelcome: any WelcomeWindows { appWindows }
    var placesOfWelcome: any WelcomeServerPlaces { serverPlaces }
    var scratchDefaultFolder: URL { scratch.defaultFolder }
}

@MainActor
protocol WelcomeWindows: AnyObject {
    var windows: [WindowModel] { get }
    func project(at root: URL) -> ProjectStore?
    func select(_ project: ProjectStore, keepsInbox: Bool)
}

extension AppWindows: WelcomeWindows {}

@MainActor
protocol WelcomeServerPlaces: AnyObject {
    func openListedOnServer(_ root: URL, in window: WindowModel?) -> Result<ProjectStore, ServerFolderRefusal>
}

extension ServerPlaces: WelcomeServerPlaces {}
