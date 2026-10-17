import DrakkarCore
import DrakkarServices
import Foundation
import Observation
import os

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
    /// Agents that need you inside, shown while the group is folded.
    package var needsYou: Int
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

/// Welcome and the first run: the project list with groups, folders found in Claude Code, `claude`.
@Observable
package final class WelcomeStore {
    /// True once the folders were looked for.
    package private(set) var hasScanned = false
    /// True when `claude` cannot be found.
    package private(set) var claudeMissing = false
    /// True when the `claude` chosen in Settings or with Choose… is not a program, so the warning
    /// does not send the user to `PATH`.
    package private(set) var chosenClaudeIsWrong = false
    /// Text in the search field.
    package var query = ""
    /// A group being created, its name field shown in the list.
    package private(set) var newGroup: NewGroupTarget?
    /// The project whose name is a field.
    package private(set) var renamingProject: URL?
    /// The group whose name is a field.
    package private(set) var renamingGroup: String?
    /// A message for the bottom right of the window, such as a folder that is gone.
    package private(set) var notice: String?

    @ObservationIgnored package let app: AppStore
    @ObservationIgnored private let finder: any ClaudeProjectFinder
    @ObservationIgnored private let home: String
    private var expanded: Set<String> = []
    private var activity: [String: Date] = [:]
    private var scanned: [FoundProject] = []

    private static let log = Logger(subsystem: "dev.drakkar", category: "app")
    /// The first run lists this many folders found in Claude Code.
    package static let foundLimit = 5
    /// Number of tile colours the UI has.
    package static let tintCount = 8

    /// Creates the store; ``refresh()`` fills it.
    package init(
        app: AppStore,
        finder: any ClaudeProjectFinder,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.app = app
        self.finder = finder
        self.home = PathKey.normalized(home)
    }

    /// True when the list is empty: the first run shows instead.
    package var isFirstRun: Bool {
        app.knownProjects.isEmpty
    }

    /// Looks for folders in Claude Code and for `claude` again.
    package func refresh() async {
        let projects = await finder.projects().map {
            FoundProject(folder: $0.folder, sessions: $0.sessions, lastActivity: $0.lastActivity)
        }
        activity = Dictionary(projects.map { (PathKey.normalized($0.folder), $0.lastActivity) }) { first, _ in first }
        scanned = projects
        hasScanned = true
        await checkClaude()
    }

    /// Checks again whether `claude` can be found.
    package func checkClaude() async {
        if case .missing(let configured) = await app.locateClaude() {
            claudeMissing = true
            chosenClaudeIsWrong = configured != nil
        } else {
            claudeMissing = false
            chosenClaudeIsWrong = false
        }
    }

    /// Uses the `claude` the user picked and checks again.
    package func useClaude(at path: String) async {
        await app.useClaude(at: path)
        await checkClaude()
    }

    /// Folders found in `~/.claude/projects` that are not in the list yet, newest first.
    package var found: [FoundProject] {
        scanned.filter { candidate in
            let key = PathKey.normalized(candidate.folder)
            // Home and the root are where claude runs for quick questions, not projects.
            return key != home && key != "/" && app.knownProject(at: candidate.folder) == nil
        }
    }

    /// The first folders found in Claude Code, for the first run.
    package var firstRunFound: [FoundProject] {
        Array(found.prefix(Self.foundLimit))
    }

    // MARK: - Opening

    /// Opens a project or found folder in a window.
    package func open(_ folder: URL) async {
        guard app.folderExists(folder) else {
            notice = Self.goneNotice(folder)
            return
        }
        let project = await app.open(folder)
        app.select(project)
    }

    /// The project at `folder` for its Workspace settings: the open one, else opened in a window.
    ///
    /// - Returns: `nil` when the folder is gone; the notice says so, as for Open.
    package func projectForSettings(_ folder: URL) async -> ProjectStore? {
        if let open = app.project(at: folder) { return open }
        guard app.folderExists(folder) else {
            notice = Self.goneNotice(folder)
            return nil
        }
        return await app.open(folder)
    }

    private static func goneNotice(_ folder: URL) -> String {
        "\(folder.lastPathComponent) is not on disk any more"
    }

    /// The UI showed the notice.
    package func noticeShown() {
        notice = nil
    }

    // MARK: - Rows

    /// The projects filed in group `name`, the ones a search hides included.
    package func projectCount(inGroup name: String) -> Int {
        app.knownProjects.count { $0.group == name }
    }

    /// The list top to bottom: groups with their projects, then the ungrouped projects.
    ///
    /// A search keeps the projects whose name or path matches and unfolds their groups.
    package var rows: [WelcomeRow] {
        let projects = app.knownProjects.map(projectRow)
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
        for name in app.groupNames {
            let inside = visible.filter { $0.group == name && PathKey.normalized($0.root) != moving }
            if searching, inside.isEmpty { continue }
            let collapsed = !searching && app.isGroupCollapsed(name)
            rows.append(
                .group(
                    WelcomeGroupRow(
                        name: name,
                        projects: inside.count,
                        needsYou: inside.reduce(0) { $0 + $1.needsYou },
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

    /// Agents working and waiting in open projects, for the status bar.
    package var agentCounts: (working: Int, needsYou: Int) {
        let statuses = app.projects.flatMap(\.tabs).flatMap(\.orderedPanes).filter { $0.kind == .claude }
            .map(\.displayStatus)
        return (statuses.count { $0 == .working }, statuses.count { $0 == .needsYou })
    }

    private var newGroupProject: String? {
        if case .project(let root) = newGroup { return PathKey.normalized(root) }
        return nil
    }

    func projectRow(_ project: Project) -> WelcomeProjectRow {
        let key = PathKey.normalized(project.root)
        let open = app.project(at: project.root)
        let tabs =
            open.map(Self.liveTabs) ?? app.savedLayout(for: project.root).map { Self.savedTabs($0, root: key) } ?? []
        return WelcomeProjectRow(
            root: project.root,
            name: project.name,
            path: displayPath(key),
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

    /// `~/Projects/drakkar` for a folder in the home folder.
    package func displayPath(of folder: URL) -> String {
        displayPath(PathKey.normalized(folder))
    }

    /// `~/Projects/drakkar` for a path in the home folder.
    package func displayPath(_ path: String) -> String {
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private static func liveTabs(_ project: ProjectStore) -> [WelcomeTab] {
        project.orderedTabs.filter { $0.content == .panes }.map { tab in
            let panes = tab.orderedPanes
            let lead = tab.statusPane ?? panes.first
            let detail = lead?.statusDetail ?? lead?.sessionTitle ?? lead.map(\.terminalTitle) ?? ""
            let word = lead?.kind == .claude ? lead?.statusWord ?? "" : ""
            return WelcomeTab(
                name: project.title(of: tab),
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
                let resumes = panes.contains { $0.kind == .claude && $0.sessionID != nil }
                return WelcomeTab(
                    name: tab.title ?? fallback,
                    kind: kind,
                    status: .idle,
                    panes: panes.count,
                    activity: resumes ? "claude resumes its session" : (kind == .claude ? "starts claude" : "shell"),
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
        app.setGroup(name, collapsed: !app.isGroupCollapsed(name))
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
            app.addGroup(name, moving: root)
        } else {
            app.addGroup(name)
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
        app.renameKnownProject(root, to: name)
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
        guard app.renameGroup(group, to: name) else { return false }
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
