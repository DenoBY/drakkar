import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The worktrees of a workspace of several repositories once added, before anything is copied into them.
private struct AddedGroup: Sendable {
    let name: String
    let branch: String
    let folder: URL
    /// The workspace's block: ten ports in a row for each project of the folder.
    let ports: PortBlock?
    /// Each chosen project's ten, by ``WorktreeGroupPath/key(_:)`` of its main checkout.
    let projectPorts: [String: PortBlock]
}

extension DiskWorkspaceMaker {
    package func nextFreeGroupName(in options: GroupWorkspaceOptions, excluding: Set<String>) async throws -> String {
        // Not while a worktree is being added: git fails to list one whose files it has not written yet.
        try await addGate.run {
            numbers.next(after: try await usedGroupNames(options).union(excluding), in: numberFolders(of: options))
        }
    }

    package func createGroup(
        _ options: GroupWorkspaceOptions,
        events: @escaping @Sendable (GroupCreationEvent) -> Void
    ) async throws(GroupCreationError) -> PreparedGroup {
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
        for project in options.projects { await worktreesAdded(project.project) }
        events(.added(folder: added.folder))
        let (name, branch, folder) = (added.name, added.branch, added.folder)
        let workspace = { (path: URL) in Workspace(name: name, path: path, branch: branch, isMain: false) }
        var root = PreparedWorkspace(workspace: workspace(folder), ports: added.ports)
        let leaving = options.allProjects + [location]
        let rootKey = WorktreeGroupPath.key(options.root)
        // Before the links: what the folder takes as its own must not land in a link to the root.
        if options.projects.contains(where: { WorktreeGroupPath.key($0.project) == rootKey }) {
            // The root repository's copy list, setup and teardown are its window's, never a workspace's: they
            // would run in the folder every project shares. Only its agent files and `.drakkar/workspace/` come along.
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
                FailedCopy(path: options.root.path(percentEncoded: false), reason: ErrorText.of(error))
            )
        }
        var members: [PreparedWorkspace] = []
        var copied = CopyProgress()
        for project in options.orderedProjects where WorktreeGroupPath.key(project.project) != rootKey {
            let path = WorkspaceGroup.memberFolder(of: project.project, root: options.root, in: folder)
            let before = copied
            let member = await prepare(
                workspace(path),
                ports: added.projectPorts[WorktreeGroupPath.key(project.project)],
                groupPorts: added.ports,
                in: project.project,
                preferences: project.preferences,
                progress: { events(.copied(before.adding($0))) }
            )
            copied = copied.adding(member.copied)
            members.append(member)
        }
        return PreparedGroup(
            name: name,
            branch: branch,
            // Spelled as this machine's disk resolves it, as git prints worktrees: the record and the projects' lists
            // match it, and a client on another machine cannot resolve it on its own disk.
            folder: folder.resolvingSymlinksInPath(),
            ports: added.ports,
            root: root,
            members: members
        )
    }

    package func addGroupProject(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int
    ) async throws -> PreparedWorkspace {
        guard try await gitCall({ try await git.hasCommits(in: project.project) }) else {
            throw WorktreeError.needsFirstCommit
        }
        let path = WorkspaceGroup.memberFolder(of: project.project, root: group.root, in: group.folder)
        let given = try await addGate.run { () async throws -> (ports: PortBlock?, groupPorts: PortBlock?) in
            guard try await !gitCall({ try await git.branchExists(group.branch, in: project.project) }) else {
                throw WorktreeError.branchTaken(group.branch)
            }
            var marker = self.marker(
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
        await worktreesAdded(project.project)
        return await prepare(
            Workspace(name: group.name, path: path, branch: group.branch, isMain: false),
            ports: given.ports,
            groupPorts: given.groupPorts,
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
            if let file = try? await git.gitPath(DrakkarWorktreeMarker.fileName, in: member.worktree),
                let marker = WorktreeMarkers.read(at: file, log: platform.log)
            {
                markers.append(marker)
            }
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

    /// Chooses the name and the branch, makes the folder and adds every chosen project's worktree, the
    /// root's own first; when one fails, those already added are taken back.
    private func addGroupWorktrees(
        _ options: GroupWorkspaceOptions,
        location: URL
    ) async throws(GroupCreationError) -> AddedGroup {
        let projects = options.orderedProjects
        let name = try await chooseGroupName(options)
        for folder in numberFolders(of: options) { numbers.raise(to: name, in: folder) }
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
            try prepareRoot(location)
            if !rootIsProject {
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
            projectPorts[key] = places[key].flatMap { place in ports.map { $0.part(place, size: self.ports.blockSize) }
            }
            let path = WorkspaceGroup.memberFolder(of: project.project, root: options.root, in: folder)
            do {
                var marker = self.marker(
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
        return AddedGroup(name: name, branch: branch, folder: folder, ports: ports, projectPorts: projectPorts)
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

    /// The typed name, checked in every project and in the root's folder of workspaces, or the next free one.
    private func chooseGroupName(_ options: GroupWorkspaceOptions) async throws(GroupCreationError) -> String {
        let used = try await groupRefusal(by: options.root) { try await usedGroupNames(options) }
        guard let chosen = options.name else { return numbers.next(after: used, in: numberFolders(of: options)) }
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
        let folders = options.layout.workspacesFolder(project: options.root)
        let beside = try? FileManager.default.contentsOfDirectory(atPath: folders.path(percentEncoded: false))
        used.formUnion(beside ?? [])
        if let root = options.layout.root { used.formUnion(trashedNames(in: folders, root: root)) }
        return used
    }

    /// The folders whose numbers a workspace of the folder passes: the root's folder of workspaces and each chosen
    /// project's, whose branches the workspace's name also takes.
    private func numberFolders(of options: GroupWorkspaceOptions) -> [URL] {
        [options.layout.workspacesFolder(project: options.root)]
            + options.projects.map { $0.layout.workspacesFolder(project: $0.project) }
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

    // MARK: - The root's files

    package func provideRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async -> [FailedCopy] {
        let settings = await self.settings(of: root, preferences: preferences)
        var failures: [FailedCopy] = []
        var copies = PlainRootCopies(synced: settings.syncedRoots)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // A root repository's copy list is its window's: only its agent files come along.
            if WorkspaceNotes.folder(of: root) != nil {
                let entries = try RootLinks.linkedNames(root: root, leaving: leaving, agents: agents)
                copies = RootLinks.copies(settings: settings, root: root, entries: entries, agents: agents)
            }
        } catch {
            return [FailedCopy(path: root.path(percentEncoded: false), reason: ErrorText.of(error))]
        }
        failures += copies.refused.map { FailedCopy(path: $0, reason: PlainRootCopies.nestedReason) }
        // Only what is not there yet is copied and noted: an entry left from before may hold edits.
        let fresh = copies.copied.filter { name in
            var info = stat()
            return lstat(folder.appending(path: name).path(percentEncoded: false), &info) != 0
        }
        let copied = await copier.copy(paths: fresh + copies.copiedInside, from: root, to: folder, progress: nil)
        failures += copied.failures
        do {
            try RootCopyNotes.note(fresh, in: folder, sha256: platform.sha256)
        } catch {
            // Unnoted, the copies count as edited: Delete leaves them in the folder.
            failures.append(FailedCopy(path: PlainRootCopies.notesName, reason: ErrorText.of(error)))
        }
        await provideAgentFiles(from: root, into: folder, roots: copies.synced)
        failures += await copyDrakkarFolder(from: root, to: folder)
        return failures
    }

    /// Gives the worktree of a root that is a repository its agent files and the `.drakkar/workspace/` its checkout
    /// lacks, as ``prepare(_:ports:groupPorts:in:agentFilesBase:preferences:progress:)`` does, without its copy list.
    func provideOwnRootFiles(_ root: URL, into folder: URL, preferences: ProjectPreferences) async -> [FailedCopy] {
        let settings = await self.settings(of: root, preferences: preferences)
        await provideAgentFiles(from: root, into: folder, roots: settings.syncedRoots)
        var info = stat()
        let drakkar = folder.appending(path: WorkspaceConfig.folderPath, directoryHint: .isDirectory)
        guard stat(drakkar.path(percentEncoded: false), &info) != 0 else { return [] }
        return await copyDrakkarFolder(from: root, to: folder)
    }

    package func linkRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async throws -> [FailedCopy] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = try await rootFileNames(root, leaving: leaving, preferences: preferences)
        return RootLinks.link(names, of: root, into: folder)
    }

    package func refusedRootCopies(
        of root: URL,
        projects: [URL],
        copy: [String],
        sync: [String],
        removedPresets: [String]
    ) async -> [String] {
        let settings = ProjectWorkspaceSettings(copy: copy, sync: sync, removedPresets: removedPresets, agents: agents)
        let entries = (try? RootLinks.linkedNames(root: root, leaving: projects, agents: agents)) ?? []
        return RootLinks.copies(settings: settings, root: root, entries: entries, agents: agents).refused
    }

    /// The names of the entries of `root` a workspace's folder links to: of a root repository only what it ignores,
    /// as anything else is its work or in the workspace's worktree already; of a root without git all but what its
    /// copy list takes.
    func rootFileNames(_ root: URL, leaving: [URL], preferences: ProjectPreferences) async throws -> [String] {
        let names = try RootLinks.linkedNames(root: root, leaving: leaving, agents: agents)
        var info = stat()
        guard !names.isEmpty, lstat(root.appending(path: ".git").path(percentEncoded: false), &info) == 0 else {
            let settings = await self.settings(of: root, preferences: preferences)
            let taken = RootLinks.copies(settings: settings, root: root, entries: names, agents: agents).taken
            return names.filter { !taken.contains($0) }
        }
        let ignored = try await copier.ignored(names, in: root)
        return names.filter { ignored.contains($0) || ignored.contains($0 + "/") }
    }
}
