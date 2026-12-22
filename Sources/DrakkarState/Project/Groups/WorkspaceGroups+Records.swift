import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// How one request to ``WorkspaceGroups/addProject(_:to:)`` ended.
package typealias GroupProjectResult = Result<WorkspaceModel, WorkspaceCreationFailure>

/// The records of the workspaces of a folder of several repositories: the folder's own store lists each as one
/// workspace, at its folder; each project's worktree in it is read by that project's member store.
extension WorkspaceGroups {
    // MARK: - Records

    /// Brings the workspaces of this folder of several repositories in line with the records and with the
    /// markers of the projects' worktrees.
    ///
    /// A worktree whose marker names a workspace no record knows, such as after the saved state was lost,
    /// makes the record again; a project a marker adds to a known one joins it. A root that is a
    /// repository lists each folder as its own worktree; any other root gets a row per record here, which
    /// stays while it has tabs once its folder is gone.
    ///
    /// - Parameter listed: The watch of the store whose list just changed: only its markers are read for records.
    ///   `nil` reads every store's, as once the members are read.
    func syncGroupModels(listed: ProjectWatch? = nil) async {
        guard owner == nil, case .multiRepo = model.repository, let app else { return }
        // While the members are read, each one's list waits for the one pass after all of them.
        if listed != nil, isLoadingMembers { return }
        let present = await groupFolders(app, of: listed.map { [$0] } ?? [watch] + members.map(\.watch))
        // Re-check after await: the project may have closed, or its members be read again.
        guard !model.isClosed else { return }
        syncGroupModels(listed: listed, present: present)
    }

    /// Brings the workspaces in line as ``syncGroupModels(listed:)`` does, with what ``groupFolders(_:of:)`` read.
    func syncGroupModels(listed: ProjectWatch?, present: [String: Bool]) {
        guard owner == nil, case .multiRepo = model.repository, let app else { return }
        if listed != nil, isLoadingMembers { return }
        recoverGroups(app, from: listed.map { [$0] } ?? [watch] + members.map(\.watch), present: present)
        let groups = app.groupsApp.workspaceGroups(of: model.project.root)
        for row in model.workspaces {
            if let group = groups.first(where: { PathKey.normalized($0.folder) == PathKey.normalized(row.path) }),
                row.record.groupID != group.id
            {
                row.record.groupID = group.id
            }
        }
        guard !model.repository.isGit else { return }
        delegate?.listGroups(groups, present: present)
    }

    /// Whether the folders ``syncGroupModels(listed:)`` goes by are there for every store's list; empty without the
    /// app.
    func groupFolders() async -> [String: Bool] {
        guard let app else { return [:] }
        return await groupFolders(app, of: [watch] + members.map(\.watch))
    }

    /// Whether the folders ``syncGroupModels(listed:)`` goes by are there, by normalized path: the worktrees whose
    /// markers name a workspace of several repositories, and the workspaces' folders of a root without git.
    ///
    /// A folder its machine could not tell of is left out.
    private func groupFolders(_ app: any WorkspaceGroupsApp, of watches: [ProjectWatch]) async -> [String: Bool] {
        var folders = watches.flatMap { watch in
            (watch.inventory?.entries ?? []).compactMap { entry in
                entry.marker?.groupID == nil ? nil : entry.worktree.path
            }
        }
        if !model.repository.isGit { folders += app.groupsApp.workspaceGroups(of: model.project.root).map(\.folder) }
        var present: [String: Bool] = [:]
        for folder in folders {
            let key = PathKey.normalized(folder)
            guard present[key] == nil else { continue }
            present[key] = await model.services.files.isFolder(folder)
        }
        return present
    }

    /// Makes records from the markers of the projects' worktrees, as `watches` last listed them.
    ///
    /// - Parameters:
    ///   - app: The app, which keeps the records.
    ///   - watches: The watches of the stores whose lists are read.
    ///   - present: Whether the worktrees' folders are there: only one surely there makes a record.
    private func recoverGroups(_ app: any WorkspaceGroupsApp, from watches: [ProjectWatch], present: [String: Bool]) {
        let found = recoverable(in: watches.map(\.inventory), present: present)
        let rootKey = PathKey.normalized(model.project.root)
        for (id, entries) in found.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let members = entries.map { found in
                WorkspaceGroup.Member(
                    project: URL(filePath: found.marker.projectRoot, directoryHint: .isDirectory),
                    worktree: found.entry.worktree.path,
                    base: found.marker.base
                )
            }
            if var group = app.groupsApp.all.first(where: { $0.id == id }) {
                let missing = members.filter { group.member(of: $0.project) == nil }
                guard !missing.isEmpty else { continue }
                // The root's own worktree comes first, whichever list named it last.
                let missingRoot = missing.filter { PathKey.normalized($0.project) == rootKey }
                group.members = missingRoot + group.members + missing.filter { !missingRoot.contains($0) }
                app.groupsApp.keepGroup(group)
                continue
            }
            guard let first = entries.first else { continue }
            let rootMember = members.first { PathKey.normalized($0.project) == rootKey }
            let folder = rootMember?.worktree ?? first.entry.worktree.path.deletingLastPathComponent()
            app.groupsApp.keepGroup(
                WorkspaceGroup(
                    id: id,
                    name: first.marker.name,
                    branch: first.marker.branch,
                    root: model.project.root,
                    folder: folder,
                    members: (rootMember.map { [$0] } ?? []) + members.filter { $0 != rootMember },
                    parent: first.marker.parent.map { URL(filePath: $0, directoryHint: .isDirectory) },
                    task: first.marker.task,
                    createdBy: first.marker.createdBy
                )
            )
        }
    }

    // MARK: - Add a project

    /// Adds a project of this folder of several repositories to one of its workspaces, without asking: a
    /// worktree at `<folder>/<project>` on the workspace's branch, made from the project's main branch,
    /// with its ten ports of the workspace's block, then the project's copy and setup.
    ///
    /// A notice says where the worktree came from, or what its setup did wrong.
    ///
    /// - Parameters:
    ///   - root: Root of the project: a repository on the folder's first level not in the workspace.
    ///   - workspace: The workspace's row.
    /// - Returns: The row, or why the project was not added.
    package func addProject(_ root: URL, to workspace: WorkspaceModel) async -> GroupProjectResult {
        guard let group = workspaceGroup(of: workspace) else { return .failure(.notARepository) }
        let key = PathKey.normalized(root)
        guard let project = model.repository.projects.first(where: { PathKey.normalized($0.path) == key }),
            !project.isRoot
        else { return .failure(.unavailable("\(root.lastPathComponent) is not a project of \(model.project.name).")) }
        guard group.member(of: project.path) == nil else {
            return .failure(.unavailable("\(project.name) is in \(workspace.name) already."))
        }
        // Before the first await: a second Add of the same project, or one into a workspace being merged or
        // deleted, is refused here; Delete in turn waits for the Add.
        if delegate?.isBeingFinished(workspace) == true {
            return .failure(.unavailable("\(workspace.name) is being merged or deleted. Try again when that is done."))
        }
        guard startAdding(project.path, to: group.id) else {
            return .failure(.unavailable("\(project.name) is being added to \(workspace.name)."))
        }
        defer { endAdding(project.path, to: group.id) }
        let options: GroupProjectOptions
        do {
            options = GroupProjectOptions(
                project: project.path,
                layout: try await model.services.worktrees.layout(
                    for: project.path,
                    settings: app?.settings ?? Settings()
                ),
                base: mainBranch(of: project.path),
                preferences: app?.preferencesApp.preferences(for: project.path)
                    ?? ProjectPreferences(root: project.path)
            )
        } catch {
            return .failure(.unavailable(ErrorText.of(error)))
        }
        let created: CreatedWorkspace
        do {
            let folderProjects = model.repository.projects.map(\.path)
            created = try await model.services.worktrees.addGroupProject(
                options,
                to: group,
                place: folderProjects.firstIndex { PathKey.normalized($0) == key } ?? folderProjects.count,
                projects: WorkspaceGroup.projectNames(
                    of: group.members.map(\.project) + [project.path],
                    in: folderProjects
                )
            )
        } catch WorktreeError.branchTaken(let branch) {
            return .failure(.branchName(.takenIn(branch: branch, repository: project.name)))
        } catch {
            return .failure(.unavailable(ErrorText.of(error)))
        }
        return await keepAdded(created, project: project, base: options.base, to: workspace, of: group.id)
    }

    /// Puts the worktree `created` of `project` in the record of the workspace `id` and tells how it went.
    ///
    /// A workspace that went meanwhile leaves the worktree an ordinary workspace of its project: a record
    /// kept now would bring the workspace back.
    private func keepAdded(
        _ created: CreatedWorkspace,
        project: RootProject,
        base: String,
        to workspace: WorkspaceModel,
        of id: UUID
    ) async -> GroupProjectResult {
        if let run = created.setupRun {
            model.services.workspaceRuns.record(run, as: .setup, in: PathKey.normalized(created.workspace.path))
        }
        let key = PathKey.normalized(project.path)
        let member = members.first { PathKey.normalized($0.model.project.root) == key }
        // Re-check after await: the workspace may have gone meanwhile.
        guard var group = workspaceGroups.first(where: { $0.id == id }),
            model.workspaces.contains(where: { $0 === workspace }), workspaceGroup(of: workspace)?.id == id
        else {
            await app?.groupsApp.clearGroupID(of: created.workspace.path)
            member?.watch.scheduleRefresh()
            let folder = created.workspace.path.lastPathComponent
            return .failure(
                .unavailable(
                    "\(workspace.name) went while \(project.name) was being added. Its worktree \(folder) stays as "
                        + "an ordinary workspace of \(project.name)."
                )
            )
        }
        if group.member(of: project.path) == nil {
            group.members.append(
                WorkspaceGroup.Member(
                    project: project.path,
                    // Spelled as the record's folder, which the workspace's machine resolved.
                    worktree: WorkspaceGroup.memberFolder(of: project.path, root: group.root, in: group.folder),
                    base: base
                )
            )
        }
        app?.groupsApp.keepGroup(group)
        delegate?.recordWorkspaceEvent(.projectAdded(name: project.name, workspace: PathKey.normalized(workspace.path)))
        if let problem = Self.setupProblem(of: created) {
            delegate?.notice = .failure(
                title: "Added \(project.name) to \(workspace.name) with problems",
                detail: problem
            )
        } else {
            delegate?.notice = addedProjectNotice(
                project.name,
                to: workspace,
                branch: group.branch,
                base: base,
                setup: member?.settings.snapshot().setup
            )
        }
        member?.watch.scheduleRefresh()
        return .success(workspace)
    }

    /// What went wrong with the copy or setup of a project whose own window is not there to show it.
    static func setupProblem(of created: CreatedWorkspace) -> String? {
        var problems: [String] = []
        if !created.failedCopies.isEmpty {
            problems.append("not copied: " + created.failedCopies.map(\.path).joined(separator: ", "))
        }
        switch created.setup {
        case .needsApproval(_, _, .repository):
            problems.append("its setup from \(WorkspaceConfig.relativePath) is not approved, so it did not run")
        case .needsApproval(_, _, .agent):
            problems.append("its setup waits for Allow, so it did not run")
        case .needsApproval(_, _, .projectFile):
            problems.append(
                "its setup moved from \(WorkspaceConfig.relativePath) waits for Allow, so it did not run"
            )
        case .needsApproval(_, _, .thisMac):
            problems.append("its setup is not approved, so it did not run")
        case .finished(let result) where !result.succeeded:
            problems.append("its setup exited with code \(result.status)")
        case .couldNotStart(let reason):
            problems.append("its setup did not start: \(reason)")
        case .keptChanges(let file):
            problems.append("its setup did not run: \(file) was changed there")
        case .finished, .cancelled, .timedOut, nil:
            break
        }
        return problems.isEmpty ? nil : problems.joined(separator: "; ")
    }
}
