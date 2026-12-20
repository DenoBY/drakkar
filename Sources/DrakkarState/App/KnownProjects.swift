import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the projects Welcome lists need from the app: its open projects, its clock, a save once they changed, and
/// the window its notices show in.
@MainActor
protocol KnownProjectsDelegate: AnyObject {
    var now: () -> Date { get }
    func scheduleSave()
    func project(at root: URL) -> ProjectStore?
    func closeProject(_ project: ProjectStore)
    func syncPlaces(of project: ProjectStore)
    var appNoticeWindow: NoticeWindow? { get }
}

/// The projects Welcome lists, its groups, the tabs of the projects that are not open, and the places of the
/// projects on the machines.
@Observable
package final class KnownProjects {
    /// Projects listed on Welcome, newest first.
    package internal(set) var all: [Project] = []
    /// Welcome groups in display order, empty ones included.
    package internal(set) var groups: [ProjectGroup] = []
    /// Tabs of projects that are not open, by root: they come back when the project opens again.
    package internal(set) var savedLayouts: [URL: ProjectLayout] = [:]
    @ObservationIgnored let services: StoreServices
    @ObservationIgnored let noticeCenter: NoticeCenter
    /// Told when a project's places change: the servers' copies of the connections follow them.
    @ObservationIgnored let connectionsSync: ConnectionsSyncRunner?
    /// The app, which knows the open projects.
    @ObservationIgnored weak var delegate: (any KnownProjectsDelegate)?

    init(services: StoreServices, noticeCenter: NoticeCenter, connectionsSync: ConnectionsSyncRunner?) {
        self.services = services
        self.noticeCenter = noticeCenter
        self.connectionsSync = connectionsSync
    }

    /// Takes the list and its groups as the saved state has them, at the start.
    func restore(_ projects: [Project], groups: [ProjectGroup]) {
        all = projects
        self.groups = groups
    }

    func now() -> Date {
        delegate?.now() ?? Date()
    }

    func scheduleSave() {
        delegate?.scheduleSave()
    }
}

// MARK: - Welcome list

extension KnownProjects {
    /// The Welcome entry of the project rooted at `root`.
    package func knownProject(at root: URL) -> Project? {
        let key = PathKey.normalized(root)
        return all.first { PathKey.normalized($0.root) == key }
    }

    func remember(_ project: Project) {
        var entry = project
        // The name and group the user gave it on Welcome outlive the open, and so do its id and its places on servers.
        if let known = knownProject(at: project.root) {
            entry.name = known.name
            entry.group = known.group
            entry.projectId = known.projectId
            entry.places = known.places
        }
        entry.lastOpened = now()
        all.removeAll { PathKey.normalized($0.root) == PathKey.normalized(project.root) }
        all.insert(entry, at: 0)
    }

    /// Group names in display order: the saved groups, then any only a project still names.
    package var groupNames: [String] {
        var names = groups.map(\.name)
        for name in all.compactMap(\.group) where !names.contains(name) {
            names.append(name)
        }
        return names
    }

    /// True when the group is folded on Welcome.
    package func isGroupCollapsed(_ name: String) -> Bool {
        groups.first { $0.name == name }?.isCollapsed ?? false
    }

    /// Notes that the user opened the listed project at `root` just now.
    func noteOpened(_ root: URL) {
        updateKnownProject(root) { $0.lastOpened = now() }
    }

    /// Renames a project in the Welcome list only; the folder and open tabs keep their names.
    package func renameKnownProject(_ root: URL, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        updateKnownProject(root) { $0.name = name }
    }

    /// Puts a project in a group, `nil` for the top level of the list.
    package func moveKnownProject(_ root: URL, toGroup group: String?) {
        if let group { ensureGroup(group) }
        updateKnownProject(root) { $0.group = group }
    }

    /// Adds a group, with `root` in it when given.
    ///
    /// - Returns: The name used: `name` trimmed, `New group` when empty, with a number when taken.
    @discardableResult
    package func addGroup(_ name: String, moving root: URL? = nil) -> String {
        let unique = uniqueGroupName(name)
        groups.append(ProjectGroup(name: unique))
        if let root {
            updateKnownProject(root) { $0.group = unique }
        } else {
            scheduleSave()
        }
        return unique
    }

    /// Renames a group and moves its projects along; a name another group has is refused.
    ///
    /// - Returns: False when the new name is empty or taken.
    @discardableResult
    package func renameGroup(_ name: String, to newName: String) -> Bool {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty else { return false }
        if newName == name { return true }
        guard !groupNames.contains(newName) else { return false }
        ensureGroup(name)
        if let index = groups.firstIndex(where: { $0.name == name }) { groups[index].name = newName }
        for index in all.indices where all[index].group == name {
            all[index].group = newName
        }
        scheduleSave()
        return true
    }

    /// Deletes a group; its projects move to the top level of the list.
    package func deleteGroup(_ name: String) {
        groups.removeAll { $0.name == name }
        for index in all.indices where all[index].group == name {
            all[index].group = nil
        }
        scheduleSave()
    }

    /// Folds or unfolds a group on Welcome.
    package func setGroup(_ name: String, collapsed: Bool) {
        ensureGroup(name)
        guard let index = groups.firstIndex(where: { $0.name == name }), groups[index].isCollapsed != collapsed else {
            return
        }
        groups[index].isCollapsed = collapsed
        scheduleSave()
    }

    /// Projects of a group, in list order; `nil` for the ungrouped ones.
    package func knownProjects(inGroup group: String?) -> [Project] {
        all.filter { $0.group == group }
    }

    private func updateKnownProject(_ root: URL, _ change: (inout Project) -> Void) {
        let key = PathKey.normalized(root)
        guard let index = all.firstIndex(where: { PathKey.normalized($0.root) == key }) else { return }
        change(&all[index])
        scheduleSave()
    }

    private func ensureGroup(_ name: String) {
        guard !groups.contains(where: { $0.name == name }) else { return }
        groups.append(ProjectGroup(name: name))
    }

    private func uniqueGroupName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "New group" : trimmed
        let taken = Set(groupNames)
        guard taken.contains(base) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }
}

// MARK: - Tabs of closed projects

extension KnownProjects {
    /// The saved tabs of a project that is not open.
    package func savedLayout(for root: URL) -> ProjectLayout? {
        let key = PathKey.normalized(root)
        return savedLayouts.first { PathKey.normalized($0.key) == key }?.value
    }

    /// Removes and returns the saved tabs of `root`, as the project opens.
    func takeSavedLayout(for root: URL) -> ProjectLayout? {
        let key = PathKey.normalized(root)
        guard let entry = savedLayouts.first(where: { PathKey.normalized($0.key) == key }) else { return nil }
        savedLayouts[entry.key] = nil
        return entry.value
    }

    /// Keeps the tabs of a project that is closing, so Welcome lists them and opening brings them back.
    func keepLayout(of project: ProjectStore) {
        let layout = project.layout()
        _ = takeSavedLayout(for: layout.root)
        guard !layout.workspaces.isEmpty else { return }
        savedLayouts[layout.root] = layout
    }

    /// Keeps the tabs of saved windows that are not reopened (On start › Show Welcome).
    func keepLayouts(of windows: [WindowLayout]) {
        keepLayouts(windows.flatMap(\.projects))
    }

    /// Keeps the saved tabs of closed projects, as read from the saved state.
    func keepLayouts(_ layouts: [ProjectLayout]) {
        for layout in layouts where !layout.workspaces.isEmpty {
            _ = takeSavedLayout(for: layout.root)
            savedLayouts[layout.root] = layout
        }
    }

    /// The tabs of closed projects that wait for Open folder: a listed project's, and those whose folder is still
    /// there or whose machine cannot tell.
    func layoutsThatWait(_ closed: [ProjectLayout]) async -> [ProjectLayout] {
        let listed = Set(all.map { PathKey.normalized($0.root) })
        var waiting: [ProjectLayout] = []
        for layout in closed {
            if listed.contains(PathKey.normalized(layout.root)) {
                waiting.append(layout)
            } else if await services.files.isFolder(layout.root) != false {
                waiting.append(layout)
            }
        }
        return waiting
    }
}
