import DrakkarCore
import Foundation
import os

/// The worktrees of a workspace of several repositories once added, before anything is copied into them.
private struct AddedGroup: Sendable {
    let name: String
    let branch: String
    let folder: URL
    /// Each chosen project's worktree, in the order added.
    let worktrees: [URL]
    /// The workspace's block: ten ports in a row for each project of the folder.
    let ports: PortBlock?
    /// Each chosen project's ten, by ``WorktreeGroupPath/key(_:)`` of its main checkout.
    let projectPorts: [String: PortBlock]
}

extension GitWorktreeManager {
    private static let groupLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    package func groupLayout(for root: URL, isRepository: Bool, settings: Settings) async throws -> WorktreeLayout {
        if isRepository { return try await layout(for: root, settings: settings) }
        // Without a common dir the folder's own path keeps two roots named alike apart.
        return WorktreeLayout(
            settings: settings,
            repoName: root.standardizedFileURL.lastPathComponent,
            commonDir: root.resolvingSymlinksInPath(),
            home: home
        )
    }

    package func nextFreeGroupName(in options: GroupWorkspaceOptions, excluding: Set<String>) async throws -> String {
        // Not while a worktree is being added: git fails to list one whose files it has not written yet.
        try await addGate.run {
            let used = try await usedGroupNames(options).union(excluding)
            var number = 1
            while used.contains("\(Self.namePrefix)\(number)") {
                number += 1
            }
            return "\(Self.namePrefix)\(number)"
        }
    }

    package func createGroup(
        _ options: GroupWorkspaceOptions,
        progress: (@Sendable (CopyProgress) -> Void)?,
        added report: (@Sendable (URL) -> Void)?
    ) async throws(GroupCreationError) -> CreatedGroup {
        guard let location = options.layout.root else {
            throw GroupCreationError(project: options.root, error: .needsWorkspaceRoot)
        }
        guard !options.projects.isEmpty else {
            throw GroupCreationError(
                project: options.root,
                error: .fileOperationFailed(path: "", reason: "A workspace needs at least one project.")
            )
        }
        for project in options.projects {
            let hasCommits = try await groupRefusal(by: project.project) {
                try await gitCall { try await git.hasCommits(in: project.project) }
            }
            guard hasCommits else { throw GroupCreationError(project: project.project, error: .needsFirstCommit) }
        }
        // Every project's add in one turn of the gate: creations alongside see these folders and branches.
        let added = try await addGate.run { () async throws(GroupCreationError) in
            try await addGroupWorktrees(options, location: location)
        }
        report?(added.folder)
        let (name, branch, folder) = (added.name, added.branch, added.folder)
        let workspace = { (path: URL) in Workspace(name: name, path: path, branch: branch, isMain: false) }
        var copied = CopyProgress()
        let counting = { (before: CopyProgress) in
            progress.map { report in
                { @Sendable (step: CopyProgress) in
                    report(CopyProgress(files: before.files + step.files, bytes: before.bytes + step.bytes))
                }
            }
        }
        let rootKey = WorktreeGroupPath.key(options.root)
        var root = CreatedWorkspace(workspace: workspace(folder), ports: added.ports)
        let leaving = options.allProjects + [location]
        // Before the links: what the folder takes as its own must not land in a link to the root.
        if options.projects.contains(where: { WorktreeGroupPath.key($0.project) == rootKey }) {
            // The root repository's copy list, setup and teardown are its window's, never a workspace's: they
            // would run in the folder every project shares. Only its agent files and `.drakkar/` come along.
            root.failedCopies += await provideOwnRootFiles(
                options.root,
                into: folder,
                preferences: options.rootPreferences
            )
        } else {
            root.failedCopies += await provideRootFiles(
                options.root,
                into: folder,
                leaving: leaving,
                preferences: options.rootPreferences
            )
        }
        do {
            root.failedCopies += try await linkRootFiles(
                options.root,
                into: folder,
                leaving: leaving,
                preferences: options.rootPreferences
            )
        } catch {
            root.failedCopies.append(
                FailedCopy(path: options.root.path(percentEncoded: false), reason: error.localizedDescription)
            )
        }
        var members: [CreatedWorkspace] = []
        let others = options.orderedProjects.filter { WorktreeGroupPath.key($0.project) != rootKey }
        let names = WorkspaceGroup.projectNames(of: options.projects.map(\.project), in: options.allProjects)
        for project in others {
            let path = WorkspaceGroup.memberFolder(of: project.project, root: options.root, in: folder)
            let result = await prepare(
                workspace(path),
                ports: added.projectPorts[WorktreeGroupPath.key(project.project)],
                groupPorts: added.ports,
                projects: names,
                in: project.project,
                preferences: project.preferences,
                progress: counting(copied)
            )
            copied.files += result.copied.files
            copied.bytes += result.copied.bytes
            members.append(result)
        }
        return CreatedGroup(
            name: name,
            branch: branch,
            folder: folder,
            ports: added.ports,
            root: root,
            members: members
        )
    }

    package func addGroupProject(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int,
        projects: [String]
    ) async throws -> CreatedWorkspace {
        guard try await gitCall({ try await git.hasCommits(in: project.project) }) else {
            throw WorktreeError.needsFirstCommit
        }
        let path = WorkspaceGroup.memberFolder(of: project.project, root: group.root, in: group.folder)
        let given = try await addGate.run { () async throws -> (ports: PortBlock?, groupPorts: PortBlock?) in
            guard try await !gitCall({ try await git.branchExists(group.branch, in: project.project) }) else {
                throw WorktreeError.branchTaken(group.branch)
            }
            var marker = Self.marker(
                name: group.name,
                branch: group.branch,
                base: project.base,
                project: project.project,
                groupID: group.id,
                parent: project.parent,
                parentBranch: project.parentBranch,
                task: group.task,
                createdBy: group.createdBy
            )
            marker.parentID = await markerID(of: project.parent)
            // In the gate: an Add alongside then sees the ten written here.
            let ports = await addedProjectPorts(in: group, place: place, project: project)
            marker.ports = ports.own
            // The shared ten of a workspace made before blocks stays the only one, as in its other markers.
            if ports.group != ports.own { marker.groupPorts = ports.group }
            try await addWorktree(at: path, project: project.project, marker: marker)
            return (marker.ports, ports.group)
        }
        return await prepare(
            Workspace(name: group.name, path: path, branch: group.branch, isMain: false),
            ports: given.ports,
            groupPorts: given.groupPorts,
            projects: projects,
            in: project.project,
            preferences: project.preferences,
            progress: nil
        )
    }

    /// The ten ports of a project added to `group` and the workspace's block, as its projects' markers keep
    /// them: the ten at `place` in the block when no project holds it, else another free ten of the block,
    /// else a new ten outside it; a workspace made before such blocks shares its one block.
    private func addedProjectPorts(
        in group: WorkspaceGroup,
        place: Int,
        project: GroupProjectOptions
    ) async -> (own: PortBlock?, group: PortBlock?) {
        var markers: [DrakkarWorktreeMarker] = []
        for member in group.members {
            // A member whose marker cannot be read only costs its ten being known as held.
            if let marker = try? await self.markers.read(in: member.worktree) { markers.append(marker) }
        }
        guard let first = markers.first(where: { $0.groupPortBase != nil }) else {
            let shared = markers.lazy.compactMap(\.ports).first
            return (shared, shared)
        }
        guard let block = first.groupPorts else { return (nil, nil) }
        let size = ports.blockSize
        let held = markers.compactMap(\.ports)
        let tens = (0..<(block.count / size)).map { block.part($0, size: size) }
        let preferred = tens.indices.contains(place) ? [tens[place]] : []
        if let free = (preferred + tens).first(where: { ten in !held.contains(where: ten.overlaps) }) {
            return (free, block)
        }
        return (await allocatePorts(for: [project.project], layout: project.layout), block)
    }

    package func setGroupID(_ id: UUID?, of worktree: URL) async throws {
        try await markers.update(in: worktree) { $0.groupID = id }
    }

    /// Chooses the name and the branch, makes the folder and adds every chosen project's worktree, the
    /// root's own first; when one fails, those already added are taken back.
    private func addGroupWorktrees(
        _ options: GroupWorkspaceOptions,
        location: URL
    ) async throws(GroupCreationError) -> AddedGroup {
        let projects = options.orderedProjects
        let name = try await chooseGroupName(options)
        var branch = ""
        // Checked in every project before anything is made: a taken branch then costs no rollback.
        for project in projects {
            branch = try await groupRefusal(by: project.project) {
                try await chooseBranch(options.branch, name: name, in: project.project)
            }
        }
        let folder = options.layout.workspacesFolder(project: options.root)
            .appending(path: name, directoryHint: .isDirectory)
        let rootKey = WorktreeGroupPath.key(options.root)
        let rootIsProject = projects.first.map { WorktreeGroupPath.key($0.project) == rootKey } ?? false
        try await groupRefusal(by: options.root) {
            try Self.prepareRoot(location)
            if rootIsProject {
                await excludeProjects(options.allProjects, of: options.root)
            } else {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }
        // One block for the whole workspace, ten ports for each project of the folder by its place: a project
        // added later finds its ten free, and each setup knows where its neighbours listen.
        let places = Self.portPlaces(of: options)
        let ports = await allocatePorts(for: projects.map(\.project), layout: options.layout, count: places.count)
        var projectPorts: [String: PortBlock] = [:]
        var added: [(project: URL, worktree: URL)] = []
        for project in projects {
            let key = WorktreeGroupPath.key(project.project)
            projectPorts[key] = places[key].flatMap { place in ports.map { $0.part(place, size: self.ports.blockSize) } }
            let path = WorkspaceGroup.memberFolder(of: project.project, root: options.root, in: folder)
            do {
                var marker = Self.marker(
                    name: name,
                    branch: branch,
                    base: project.base,
                    project: project.project,
                    groupID: options.id,
                    parent: project.parent,
                    parentBranch: project.parentBranch,
                    task: options.task,
                    createdBy: options.createdBy
                )
                marker.parentID = await markerID(of: project.parent)
                marker.paneID = options.paneID
                marker.sessionID = options.sessionID
                if options.setupTrial { marker.setupTrial = true }
                marker.ports = projectPorts[key]
                marker.groupPorts = ports
                try await addWorktree(at: path, project: project.project, marker: marker)
                added.append((project.project, path))
            } catch {
                var made = added
                // git may refuse after making the worktree, as when a post-checkout hook fails: it goes back too.
                if await holdsWorktree(at: path, on: branch, in: project.project) {
                    made.append((project.project, path))
                }
                let leftBehind = await rollBack(made, branch: branch, folder: folder)
                throw GroupCreationError(
                    project: project.project,
                    error: Self.worktreeError(error),
                    leftBehind: leftBehind
                )
            }
        }
        return AddedGroup(
            name: name,
            branch: branch,
            folder: folder,
            worktrees: added.map(\.worktree),
            ports: ports,
            projectPorts: projectPorts
        )
    }

    /// The place of each project of the folder in the workspace's block, by ``WorktreeGroupPath/key(_:)``:
    /// the folder's order, then a chosen project the folder does not list.
    private static func portPlaces(of options: GroupWorkspaceOptions) -> [String: Int] {
        var places: [String: Int] = [:]
        for project in options.allProjects + options.projects.map(\.project) {
            let key = WorktreeGroupPath.key(project)
            if places[key] == nil { places[key] = places.count }
        }
        return places
    }

    /// True when git lists a worktree of `project` at `path` on `branch`: one a refused `worktree add` made.
    private func holdsWorktree(at path: URL, on branch: String, in project: URL) async -> Bool {
        guard let listed = try? await git.worktrees(in: project) else { return false }
        // git prints `/private/var` where the path may say `/var`.
        let key = WorktreeGroupPath.key(path.resolvingSymlinksInPath())
        return listed.contains {
            WorktreeGroupPath.key($0.path.resolvingSymlinksInPath()) == key && $0.branch == branch
        }
    }

    /// The typed name, checked in every project and in the root's folder of workspaces, or the next free one.
    private func chooseGroupName(_ options: GroupWorkspaceOptions) async throws(GroupCreationError) -> String {
        let used = try await groupRefusal(by: options.root) { try await usedGroupNames(options) }
        guard let chosen = options.name else {
            var number = 1
            while used.contains("\(Self.namePrefix)\(number)") {
                number += 1
            }
            return "\(Self.namePrefix)\(number)"
        }
        guard !chosen.isEmpty, chosen != ".", chosen != "..", !chosen.contains("/") else {
            throw GroupCreationError(
                project: options.root,
                error: .fileOperationFailed(path: chosen, reason: "A workspace name is one folder name.")
            )
        }
        guard !used.contains(chosen) else { throw GroupCreationError(project: options.root, error: .nameTaken(chosen)) }
        return chosen
    }

    /// The names a new workspace of the folder must not take: what each chosen project uses, the branches of
    /// the others (a project added later takes the workspace's branch) and the folders beside the new one.
    private func usedGroupNames(_ options: GroupWorkspaceOptions) async throws -> Set<String> {
        var used: Set<String> = [WorktreeLocation.agentsFolder]
        let chosen = Set(options.projects.map { WorktreeGroupPath.key($0.project) })
        for project in options.projects {
            used.formUnion(try await usedNames(in: project.project, layout: project.layout))
        }
        for project in options.allProjects where !chosen.contains(WorktreeGroupPath.key(project)) {
            let refs = try await gitCall { try await git.refs(in: project) }
            used.formUnion(refs.filter { $0.kind == .local }.map(\.name))
        }
        let folders = options.layout.workspacesFolder(project: options.root).path(percentEncoded: false)
        used.formUnion((try? FileManager.default.contentsOfDirectory(atPath: folders)) ?? [])
        return used
    }

    /// Adds `/<project>/` to the root repository's `info/exclude` for each project on its first level: their
    /// worktrees sit in the root's worktree and would show there as untracked folders.
    private func excludeProjects(_ projects: [URL], of root: URL) async {
        let rootKey = WorktreeGroupPath.key(root)
        do {
            let exclude = try await gitCall { try await git.gitPath("info/exclude", in: root) }
            for project in projects where WorktreeGroupPath.key(project) != rootKey {
                try await WorkspaceFiles.excludeFolder(
                    project.standardizedFileURL.lastPathComponent,
                    excludeFile: exclude
                )
            }
        } catch {
            // Only costs untracked folders in the root's status; the workspace is still made.
            Self.groupLog.error("Excluding the projects failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Runs `body`, turning its error into a refusal by `project`.
    private func groupRefusal<T>(
        by project: URL,
        _ body: () async throws -> T
    ) async throws(GroupCreationError) -> T {
        do {
            return try await body()
        } catch {
            throw GroupCreationError(project: project, error: Self.worktreeError(error))
        }
    }
}
