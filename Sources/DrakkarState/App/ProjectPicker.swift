import DrakkarModel
import Foundation

/// A project row of the project picker under "+" in the title bar.
package struct PickerProject: Sendable, Hashable {
    package var root: URL
    package var name: String
    /// The path with `~` for the home folder.
    package var path: String
    /// One or two letters on the coloured tile, as on Welcome.
    package var initials: String
    /// Index into the tile palette, as on Welcome.
    package var tint: Int
    /// Agents of the project waiting for an answer and working.
    package var needsYou: Int
    package var working: Int
    /// Where the search matched the name, in UTF-16 offsets.
    package var nameMatch: Range<Int>?
    /// Where the search matched the path, in UTF-16 offsets.
    package var pathMatch: Range<Int>?
    /// True for a project with no place on this Mac: its row names its server.
    package var livesOnServers = false
}

/// A project open in a window, under OPEN PROJECTS.
package struct PickerOpenProject: Sendable, Hashable {
    package var project: PickerProject
    /// The worst status of its agents, the dot of its project tab.
    package var status: AgentStatus
    /// The project shown in the window the picker belongs to.
    package var isCurrent: Bool
    /// Number of the window that holds it, counted from 1; `nil` for the picker's own window.
    package var otherWindow: Int?
}

/// A project of the Welcome list that is not open, under RECENT PROJECTS.
package struct PickerRecentProject: Sendable, Hashable {
    package var project: PickerProject
    /// Its Welcome group, `nil` for the top level of the list.
    package var group: String?
    /// Last agent activity in the folder, as Welcome shows it.
    package var lastActivity: Date?
}

/// What the project picker lists: open projects, then the rest of the Welcome list.
package struct ProjectPickerList: Sendable, Hashable {
    package var open: [PickerOpenProject]
    /// In Welcome order: group by group, then the ungrouped projects.
    package var recent: [PickerRecentProject]

    /// True when neither section has a project.
    package var isEmpty: Bool {
        open.isEmpty && recent.isEmpty
    }

    /// The projects whose name or path contains `query`, with the matches marked.
    ///
    /// An empty query keeps every project and marks nothing.
    package func filtered(by query: String) -> ProjectPickerList {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return self }
        return ProjectPickerList(
            open: open.compactMap { entry in
                var entry = entry
                guard let project = Self.match(entry.project, needle) else { return nil }
                entry.project = project
                return entry
            },
            recent: recent.compactMap { entry in
                var entry = entry
                guard let project = Self.match(entry.project, needle) else { return nil }
                entry.project = project
                return entry
            }
        )
    }

    private static func match(_ project: PickerProject, _ needle: String) -> PickerProject? {
        var project = project
        project.nameMatch = range(of: needle, in: project.name)
        project.pathMatch = range(of: needle, in: project.path)
        return project.nameMatch == nil && project.pathMatch == nil ? nil : project
    }

    /// The first place `needle` occurs in `text`, ignoring case, in UTF-16 offsets.
    private static func range(of needle: String, in text: String) -> Range<Int>? {
        guard let found = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return nil
        }
        let start = text.utf16.distance(from: text.utf16.startIndex, to: found.lowerBound)
        return start..<(start + text.utf16.distance(from: found.lowerBound, to: found.upperBound))
    }
}

extension WelcomeStore {
    /// The project picker of `window`: projects open in every window, this one first in tab
    /// order, then the Welcome list without them, in its groups and order.
    package func pickerList(for window: WindowModel) -> ProjectPickerList {
        let windows = [window] + app.windowsOfWelcome.windows.filter { $0 !== window }
        let open = windows.flatMap { holder in
            holder.projects.map { project in
                PickerOpenProject(
                    project: pickerProject(project.project),
                    // A project without tabs shows the idle ring, as its tab does.
                    status: project.tabs.isEmpty ? .idle : project.status,
                    isCurrent: holder === window && holder.selectedProject === project,
                    otherWindow: holder === window
                        ? nil : (app.windowsOfWelcome.windows.firstIndex { $0 === holder }).map { $0 + 1 }
                )
            }
        }
        let closed = app.knownProjects.all.filter { app.windowsOfWelcome.project(at: $0.root) == nil }
        var recent: [PickerRecentProject] = []
        for group in app.knownProjects.groupNames {
            recent += closed.filter { $0.group == group }.map(recentProject)
        }
        recent += closed.filter { $0.group == nil }.map(recentProject)
        return ProjectPickerList(open: open, recent: recent)
    }

    /// Opens a project of RECENT PROJECTS as a new tab at the end of `window`.
    ///
    /// - Returns: False when its folder is gone, and nothing opened.
    @discardableResult
    package func openRecent(_ root: URL, in window: WindowModel) async -> Bool {
        if app.knownProjects.serverOnlyHost(ofProjectAt: root) != nil {
            switch app.placesOfWelcome.openListedOnServer(root, in: window) {
            case .success: return true
            case .failure(let refusal):
                app.noticeCenter.post(
                    .message(NoticeMessage(.error, title: Self.words(of: refusal, root))),
                    category: nil,
                    in: .project(window.id)
                )
                return true
            }
        }
        guard await app.folderExists(root) else { return false }
        // Not opened while it is being moved to the Trash: a notice in the window says so.
        await app.open(root, in: window, focus: true)
        return true
    }

    /// Shows a project of OPEN PROJECTS: its tab in its window, which comes forward.
    package func showOpen(_ root: URL) {
        guard let project = app.windowsOfWelcome.project(at: root) else { return }
        app.windowsOfWelcome.select(project, keepsInbox: false)
    }

    private func recentProject(_ project: Project) -> PickerRecentProject {
        PickerRecentProject(
            project: pickerProject(project),
            group: project.group,
            lastActivity: projectRow(project).lastActivity
        )
    }

    private func pickerProject(_ project: Project) -> PickerProject {
        let row = projectRow(project)
        return PickerProject(
            root: project.root,
            name: row.name,
            path: row.path,
            initials: row.initials,
            tint: row.tint,
            needsYou: row.needsYou,
            working: row.working,
            livesOnServers: project.livesOnServers
        )
    }
}
