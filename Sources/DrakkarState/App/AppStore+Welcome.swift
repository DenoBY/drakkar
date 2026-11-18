import DrakkarModel
import DrakkarServices
import Foundation

/// A place of a project, your branch or a workspace, where agents would be interrupted by quitting:
/// they work or wait for an answer.
package struct BusyPlace: Sendable, Hashable {
    /// What a place is, as the sidebar sorts it.
    package enum Kind: Sendable, Hashable {
        case yourBranch
        /// The main checkout of a folder without git.
        case yourFolder
        case workspace
        case agentWorktree
        case external
        /// The agent of the Scratch window.
        case scratch
        /// The agent of a `Continue in terminal` of the Inbox.
        case inbox
    }

    /// Project name as the project tab shows it.
    package var project: String
    /// The branch or workspace name, as its sidebar row reads.
    package var name: String
    package var kind: Kind
    /// The agent there, for its mark: of a project's place, the first busy one.
    package var agent: AgentKind
    /// Busy agents there, in any of its tabs and splits.
    package var agents: Int
    /// The most important status among them.
    package var status: AgentStatus
}

/// An agent's copy where quitting stops Drakkar's own work, for the quit confirmation.
package struct WorkingCopy: Sendable, Hashable {
    package var project: String
    package var name: String
}

/// Whether an agent's program can be started, for Welcome and Settings › Agents.
package enum AgentCheck: Sendable, Hashable {
    case found(path: String)
    /// Not found by the lookup; `configuredPath` is the path from Settings when that one is wrong.
    case missing(configuredPath: String?)
}

// MARK: - Welcome list

extension AppStore {
    /// The Welcome entry of the project rooted at `root`.
    package func knownProject(at root: URL) -> Project? {
        let key = PathKey.normalized(root)
        return knownProjects.first { PathKey.normalized($0.root) == key }
    }

    /// The project that opens for a click on a banner while no project window is open: the last one opened whose
    /// folder is still there, `nil` when there is none.
    package func projectToOpenForInbox() async -> URL? {
        for project in knownProjects.lastOpenedFirst where await folderExists(project.root) {
            return project.root
        }
        return nil
    }

    /// True when a request to show an Inbox item is sure to open: the first window shows a project, or a project
    /// can open for it.
    ///
    /// Without either the request would wait for a project with nothing on the screen.
    package func canShowInbox() async -> Bool {
        if windows.first?.selectedProject != nil { return true }
        return await projectToOpenForInbox() != nil
    }

    /// Group names in display order: the saved groups, then any only a project still names.
    package var groupNames: [String] {
        var names = groups.map(\.name)
        for name in knownProjects.compactMap(\.group) where !names.contains(name) {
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

    /// Drops a project from the Welcome list, and the review notes kept for it unless it is open; files
    /// and sessions stay where they are.
    package func removeKnownProject(_ root: URL) {
        let key = PathKey.normalized(root)
        knownProjects.removeAll { PathKey.normalized($0.root) == key }
        // An open project's review holds its notes and would write them back.
        if project(at: root) == nil { reviews?.forgetNotes(ofProject: root) }
        // Its saved tabs stay: Open folder brings the project back with them.
        scheduleSave()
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
        for index in knownProjects.indices where knownProjects[index].group == name {
            knownProjects[index].group = newName
        }
        scheduleSave()
        return true
    }

    /// Deletes a group; its projects move to the top level of the list.
    package func deleteGroup(_ name: String) {
        groups.removeAll { $0.name == name }
        for index in knownProjects.indices where knownProjects[index].group == name {
            knownProjects[index].group = nil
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
        knownProjects.filter { $0.group == group }
    }

    private func updateKnownProject(_ root: URL, _ change: (inout Project) -> Void) {
        let key = PathKey.normalized(root)
        guard let index = knownProjects.firstIndex(where: { PathKey.normalized($0.root) == key }) else { return }
        change(&knownProjects[index])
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

extension AppStore {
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
}

// MARK: - Quit

extension AppStore {
    /// Places with agents that work or wait for an answer, project by project, for the quit confirmation.
    package var busyPlaces: [BusyPlace] {
        projects.flatMap(busyPlaces(in:)) + (scratch.busyPlace.map { [$0] } ?? []) + inboxPanes.busyPlaces
    }

    /// Places of one project with agents that work or wait for an answer, in the order of their first tab:
    /// closing its tab asks first when there are any, since it stops them.
    ///
    /// An agent that waits only for the workspaces it created loses nothing: their agents count themselves.
    package func busyPlaces(in project: ProjectStore) -> [BusyPlace] {
        var places: [BusyPlace] = []
        var indexes: [URL: Int] = [:]
        for tab in project.tabs {
            let busy = tab.orderedPanes.filter { $0.kind.isAgent && $0.displayStatus.closingInterrupts }
            guard !busy.isEmpty else { continue }
            let workspace = project.workspace(of: tab)
            let status = AgentStatus.rollup(busy.map(\.displayStatus))
            if let index = indexes[workspace.path] {
                places[index].agents += busy.count
                places[index].status = AgentStatus.rollup([places[index].status, status])
                continue
            }
            indexes[workspace.path] = places.count
            places.append(
                BusyPlace(
                    project: project.project.name,
                    name: workspace.isMain ? project.mainName : workspace.name,
                    kind: Self.placeKind(of: workspace, in: project),
                    agent: busy[0].kind,
                    agents: busy.count,
                    status: status
                )
            )
        }
        return places
    }

    private static func placeKind(of workspace: WorkspaceModel, in project: ProjectStore) -> BusyPlace.Kind {
        switch workspace.kind {
        case .main: project.repository.isGit ? .yourBranch : .yourFolder
        case .workspace, .legacyWorkspace: .workspace
        case .agent: .agentWorktree
        case .external: .external
        }
    }

    /// Agents' copies of the open projects where quitting stops Drakkar's own work: a subagent of its
    /// panes, a process its tabs run or a live lock of an agent they run.
    ///
    /// By the last check, ``refreshWorkingCopies(timeout:)``. Someone else's agent or process in a
    /// copy is not here: it goes on after Drakkar quits. Nor are copies with a Drakkar tab: their agents
    /// are in ``busyPlaces``.
    package var workingCopies: [WorkingCopy] {
        projects.flatMap { project in
            project.agentWorktrees.values.flatMap(\.self).filter(project.isStoppedByQuit).map {
                WorkingCopy(project: project.project.name, name: $0.name)
            }
        }
    }

    /// The line the quit confirmation adds for working copies, `nil` when there are none.
    package var workingCopiesNote: String? {
        let count = workingCopies.count
        guard count > 0 else { return nil }
        return count == 1 ? "1 agent worktree still working" : "\(count) agent worktrees still working"
    }

    /// True when quitting should ask first: the setting is on and an agent is busy, in a tab or in a copy, or a
    /// background activity runs.
    package var shouldConfirmQuit: Bool {
        settings.askBeforeQuitWhileWorking
            && (!busyPlaces.isEmpty || !workingCopies.isEmpty || !activities.running.isEmpty)
    }

    /// True when an open project lists agents' copies, so a quit request has something to check.
    package var hasAgentCopies: Bool {
        projects.contains { !$0.agentWorktrees.values.allSatisfy(\.isEmpty) }
    }

    /// Checks which agents' copies hold Drakkar's own work, on a quit request.
    ///
    /// Only a look at the processes tells whose work runs there. Gives up after `timeout` and goes on
    /// with the subagents the hooks follow: no process counts then, since an earlier quit's result may
    /// be old.
    package func refreshWorkingCopies(timeout: Duration) async {
        let checked = projects.filter { !$0.agentWorktrees.values.allSatisfy(\.isEmpty) }
        guard !checked.isEmpty else { return }
        for project in checked { project.copiesStoppedByQuit = [] }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var answered = false
            let answer = {
                guard !answered else { return }
                answered = true
                continuation.resume()
            }
            Task { @MainActor in
                for project in checked { await project.checkCopiesStoppedByQuit() }
                answer()
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                answer()
            }
        }
    }

    /// Stops asking before quitting ("Don't ask again" in the quit confirmation).
    package func stopAskingBeforeQuit() async {
        var updated = settings
        updated.askBeforeQuitWhileWorking = false
        await saveSettings(updated)
    }

    /// Where an agent's program is, with the path from Settings when one is set.
    package func locateAgent(_ kind: AgentKind) async -> AgentCheck {
        let configured = settings.agentPaths[kind]
        guard let adapter = services.adapters[kind] else { return .missing(configuredPath: configured) }
        switch await adapter.locator.locate(configuredPath: configured) {
        case .found(let executable): return .found(path: executable.path(percentEncoded: false))
        case .notFound(let configuredPath): return .missing(configuredPath: configuredPath)
        }
    }

    /// What the agents' adapters tell about their files, copies and programs.
    package var agents: AgentRegistry {
        services.agents
    }

    /// True when a folder exists at `url`; false too when its machine cannot tell.
    package func folderExists(_ url: URL) async -> Bool {
        await services.files.isFolder(url) == true
    }
}
