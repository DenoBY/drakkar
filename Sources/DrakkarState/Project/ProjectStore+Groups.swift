import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// How one request to ``ProjectStore/addProject(_:to:)`` ended.
package typealias GroupProjectResult = Result<WorkspaceModel, WorkspaceCreationFailure>

/// The workspaces of a folder of several repositories: the folder's own store lists each as one workspace,
/// at its folder; each project's worktree in it is read by that project's member store.
extension ProjectStore {
    // MARK: - Models

    /// The workspaces of this folder of several repositories, in creation order; empty for any other
    /// project and for a member.
    package var workspaceGroups: [WorkspaceGroup] {
        guard owner == nil, case .multiRepo = repository else { return [] }
        return app?.workspaceGroups(of: project.root) ?? []
    }

    /// Returns the workspace of several repositories `workspace` is, `nil` for any other copy.
    package func workspaceGroup(of workspace: WorkspaceModel) -> WorkspaceGroup? {
        let key = PathKey.normalized(workspace.path)
        return workspaceGroups.first { group in
            group.id == workspace.groupID || PathKey.normalized(group.folder) == key
        }
    }

    /// `$DRAKKAR_PROJECTS` of the workspace of several repositories whose folder, or one of whose projects'
    /// worktrees, is at `path`: its projects as its record names them now, in the folder's order; `nil` for
    /// any other place.
    func groupProjectNames(at path: URL) -> [String]? {
        let root = owner ?? self
        let key = PathKey.normalized(path)
        guard
            let group = root.workspaceGroups.first(where: { group in
                PathKey.normalized(group.folder) == key
                    || group.members.contains { PathKey.normalized($0.worktree) == key }
            })
        else { return nil }
        return group.projectNames(in: root.repository.projects.map(\.path))
    }

    /// The workspace of several repositories one of whose projects' worktrees is at `path`, as its row
    /// model; `nil` when no workspace has a project there.
    func groupWorkspace(withMemberAt path: URL) -> WorkspaceModel? {
        let key = PathKey.normalized(path)
        guard
            let group = workspaceGroups.first(where: { group in
                group.members.contains { PathKey.normalized($0.worktree) == key }
            })
        else { return nil }
        let folder = PathKey.normalized(group.folder)
        return workspaces.first { PathKey.normalized($0.path) == folder }
    }

    /// True for a worktree the workspace of a folder of several repositories made, in a project opened in
    /// a window of its own: its row is the folder's, and nothing here may remove it or its agents' copies.
    func isOthersGroupWorktree(_ entry: ClassifiedWorktree) -> Bool {
        owner == nil && repository.projects.isEmpty && entry.marker?.groupID != nil
    }

    /// Brings the workspaces of this folder of several repositories in line with the records and with the
    /// markers of the projects' worktrees.
    ///
    /// A worktree whose marker names a workspace no record knows, such as after the saved state was lost,
    /// makes the record again; a project a marker adds to a known one joins it. A root that is a
    /// repository lists each folder as its own worktree; any other root gets a row per record here, which
    /// stays while it has tabs once its folder is gone.
    ///
    /// - Parameter listed: The store whose list just changed: only its markers are read for records. `nil`
    ///   reads every store's, as once the members are read.
    func syncGroupModels(listed: ProjectStore? = nil) async {
        guard owner == nil, case .multiRepo = repository, let app else { return }
        // While the members are read, each one's list waits for the one pass after all of them.
        if listed != nil, membersLoading > 0 { return }
        let present = await groupFolders(app, of: listed.map { [$0] } ?? [self] + members)
        // Re-check after await: the project may have closed, or its members be read again.
        guard !isClosed else { return }
        syncGroupModels(listed: listed, present: present)
    }

    /// Brings the workspaces in line as ``syncGroupModels(listed:)`` does, with what ``groupFolders(_:of:)`` read.
    private func syncGroupModels(listed: ProjectStore?, present: [String: Bool]) {
        guard owner == nil, case .multiRepo = repository, let app else { return }
        if listed != nil, membersLoading > 0 { return }
        recoverGroups(app, from: listed.map { [$0] } ?? [self] + members, present: present)
        let groups = app.workspaceGroups(of: project.root)
        for model in workspaces {
            if let group = groups.first(where: { PathKey.normalized($0.folder) == PathKey.normalized(model.path) }),
                model.groupID != group.id
            {
                model.groupID = group.id
            }
        }
        guard !repository.isGit else { return }
        let wasPresent = presentWorkspaces
        listGroups(groups, present: present)
        tellWorkspacesLost(present: wasPresent)
    }

    /// Whether the folders ``syncGroupModels(listed:)`` goes by are there, by normalized path: the worktrees whose
    /// markers name a workspace of several repositories, and the workspaces' folders of a root without git.
    ///
    /// A folder its machine could not tell of is left out.
    private func groupFolders(_ app: AppStore, of stores: [ProjectStore]) async -> [String: Bool] {
        var folders = stores.flatMap { store in
            (store.watch.inventory?.entries ?? []).compactMap { entry in
                entry.marker?.groupID == nil ? nil : entry.worktree.path
            }
        }
        if !repository.isGit { folders += app.workspaceGroups(of: project.root).map(\.folder) }
        var present: [String: Bool] = [:]
        for folder in folders {
            let key = PathKey.normalized(folder)
            guard present[key] == nil else { continue }
            present[key] = await services.files.isFolder(folder)
        }
        return present
    }

    /// Puts a row per workspace in a root without git, which no worktree list names.
    ///
    /// - Parameters:
    ///   - groups: The records of the root's workspaces.
    ///   - present: Whether their folders are there; one it leaves out stays as it was.
    private func listGroups(_ groups: [WorkspaceGroup], present: [String: Bool]) {
        let known = Dictionary(workspaces.map { (PathKey.normalized($0.path), $0) }) { first, _ in first }
        let savedNames = app?.preferences(for: project.root).workspaceNames ?? [:]
        var next: [WorkspaceModel] = []
        for group in groups {
            let key = PathKey.normalized(group.folder)
            let model =
                known[key]
                ?? WorkspaceModel(path: group.folder, isMain: false, branch: group.branch, folderName: group.name)
            if known[key] == nil {
                model.rename(savedNames[key])
                // No marker keeps the folder's origin: the record does, so a child stays under its parent.
                model.update(
                    origin: WorkspaceOrigin(
                        parent: group.parent,
                        parentBranch: nil,
                        task: group.task,
                        createdBy: group.createdBy
                    )
                )
            }
            model.groupID = group.id
            model.update(branch: group.branch)
            if model.ports == nil, let ports = memberPorts(of: group) { model.update(ports: ports) }
            syncMerged(model)
            if present[key] == false {
                guard !tabs(for: model).isEmpty else { continue }
                model.markMissing()
            }
            next.append(model)
        }
        // A row whose record went keeps its tabs until they close.
        for model in workspaces where !next.contains(where: { $0 === model }) && !tabs(for: model).isEmpty {
            model.markMissing()
            next.append(model)
        }
        forgetGoneNames(savedNames, keeping: Set(next.map { PathKey.normalized($0.path) }))
        defer {
            watch.copiesWereListed = true
            askStore?.copiesListed()
        }
        guard next.map(\.path) != workspaces.map(\.path) else { return }
        let kept = Set(next.map { PathKey.normalized($0.path) })
        let gone = workspaces.filter { !kept.contains(PathKey.normalized($0.path)) }
        workspaces = next
        for workspace in gone { forgetWorkspaceState(at: workspace.path) }
        rebuildWorkspaceTree()
    }

    /// Marks the row of a workspace of a root without git merged once its projects with commits went in.
    ///
    /// The projects' rows tell it: the folder has no worktree of its own. A project with new commits since
    /// takes it back; a project its store has not listed yet changes nothing.
    private func syncMerged(_ model: WorkspaceModel) {
        guard let group = workspaceGroup(of: model) else { return }
        let rows = groupMembers(of: model).map(\.worktree)
        guard !rows.isEmpty, rows.count == group.members.count else { return }
        let merged = rows.filter(\.isMerged)
        if let first = merged.first, rows.allSatisfy({ $0.isMerged || $0.commitsAhead == 0 }) {
            if !model.isMerged {
                model.markMerged(tip: first.mergedTip, commit: first.mergeCommit)
                noteMergedInBacklog(model, commit: first.mergeCommit, wholeGroup: true)
            }
        } else if model.isMerged, rows.contains(where: { !$0.isMerged && ($0.commitsAhead ?? 0) > 0 }) {
            model.markMerged(tip: nil)
            noteMergeUndoneInBacklog(model)
        }
    }

    /// The workspace's block of ports as the projects' markers keep it, `nil` until a member store read one.
    private func memberPorts(of group: WorkspaceGroup) -> PortBlock? {
        for member in members {
            for model in member.workspaces where model.groupID == group.id {
                if let ports = model.ports { return ports }
            }
        }
        return nil
    }

    /// Makes records from the markers of the projects' worktrees, as `stores` last listed them.
    ///
    /// - Parameters:
    ///   - app: The app, which keeps the records.
    ///   - stores: The stores whose lists are read.
    ///   - present: Whether the worktrees' folders are there: only one surely there makes a record.
    private func recoverGroups(_ app: AppStore, from stores: [ProjectStore], present: [String: Bool]) {
        groupRecoveryReads += stores.count
        var found: [UUID: [(entry: ClassifiedWorktree, marker: DrakkarWorktreeMarker)]] = [:]
        for store in stores {
            for entry in store.watch.inventory?.entries ?? [] {
                // A worktree just removed may still be in a list read before.
                // An Add under way decides itself whether its worktree joins the record.
                guard let marker = entry.marker, let id = marker.groupID, marker.createdBy != .subagent,
                    !unsavedGroups.contains(id), !entry.worktree.isPrunable,
                    !addingProjects.contains(Self.addingKey(URL(filePath: marker.projectRoot), to: id)),
                    present[PathKey.normalized(entry.worktree.path)] == true
                else { continue }
                found[id, default: []].append((entry, marker))
            }
        }
        let rootKey = PathKey.normalized(project.root)
        for (id, entries) in found.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let members = entries.map { found in
                WorkspaceGroup.Member(
                    project: URL(filePath: found.marker.projectRoot, directoryHint: .isDirectory),
                    worktree: found.entry.worktree.path,
                    base: found.marker.base
                )
            }
            if var group = app.workspaceGroups.first(where: { $0.id == id }) {
                let missing = members.filter { group.member(of: $0.project) == nil }
                guard !missing.isEmpty else { continue }
                // The root's own worktree comes first, whichever list named it last.
                let missingRoot = missing.filter { PathKey.normalized($0.project) == rootKey }
                group.members = missingRoot + group.members + missing.filter { !missingRoot.contains($0) }
                app.keepGroup(group)
                continue
            }
            guard let first = entries.first else { continue }
            let rootMember = members.first { PathKey.normalized($0.project) == rootKey }
            let folder = rootMember?.worktree ?? first.entry.worktree.path.deletingLastPathComponent()
            app.keepGroup(
                WorkspaceGroup(
                    id: id,
                    name: first.marker.name,
                    branch: first.marker.branch,
                    root: project.root,
                    folder: folder,
                    members: (rootMember.map { [$0] } ?? []) + members.filter { $0 != rootMember },
                    parent: first.marker.parent.map { URL(filePath: $0, directoryHint: .isDirectory) },
                    task: first.marker.task,
                    createdBy: first.marker.createdBy
                )
            )
        }
    }

    // MARK: - Create

    /// Creates a workspace of this folder of several repositories with the projects `request.projects`
    /// names and shows what went wrong, as ``newWorkspace(_:)`` does for one repository.
    ///
    /// - Parameter request: Branch, task, the agent and the projects with their bases.
    /// - Returns: How the creation ended.
    @discardableResult
    func newGroupWorkspace(_ request: NewWorkspaceRequest) async -> WorkspaceCreationResult {
        let result = await createGroupWorkspace(request)
        guard case .failure(let failure) = result else { return result }
        switch failure {
        case .refused(let card):
            workspaceError = card
        case .notARepository, .needsFirstCommit, .branchName, .unavailable:
            notice = .failure(title: "Workspace not created", detail: failure.message)
        }
        return result
    }

    /// Creates a workspace of this folder of several repositories: its folder, a worktree of each project
    /// `request.projects` names on one new branch, and the agent's tab in the folder; all of them or none.
    ///
    /// Once the worktrees are there, the projects' setups run one after another, then the agent starts; when
    /// a project's commands need the user's answer first, one "Run this setup?" for all of them waits in
    /// ``WorkspaceSetups/groupApprovals`` and this returns (``setUpNewGroup(_:request:)``).
    ///
    /// A root that is a repository is always in it: its worktree is the folder. The name is the next `ws-N`
    /// free in every project; the branch must be free in every chosen one. The projects left out are read
    /// from the root. When any project refuses, what the others made is removed again; nothing is shown,
    /// the caller decides.
    ///
    /// - Parameters:
    ///   - request: Branch, task, the agent and the projects with their bases.
    ///   - onAdded: Called with the folder once every worktree is added, while files are still copied.
    /// - Returns: The workspace's row, or why nothing was made; `.refused` carries the card.
    package func createGroupWorkspace(
        _ request: NewWorkspaceRequest,
        onAdded: (@MainActor @Sendable (URL) -> Void)? = nil
    ) async -> WorkspaceCreationResult {
        guard owner == nil, case .multiRepo = repository else { return .failure(.notARepository) }
        let chosen = chosenProjects(of: request)
        guard chosen.contains(where: { !$0.project.isRoot }) else {
            return .failure(.unavailable("Choose at least one project."))
        }
        let branch = Self.branch(for: request)
        // Before the first await: a creation alongside that names the same branch is refused here.
        if let branch, !reservedBranches.insert(branch).inserted { return .failure(.branchName(.taken(branch))) }
        let pending = self.pending(for: request)
        creatingWorkspaces.append(pending)
        var reservedName: String?
        defer {
            creatingWorkspaces.removeAll { $0.id == pending.id }
            if let branch { reservedBranches.remove(branch) }
            if let reservedName { releaseWorkspaceName(reservedName) }
        }
        if let branch, let problem = await groupBranchProblem(branch, in: chosen.map(\.project.path)) {
            return .failure(.branchName(problem))
        }
        updatePreferences { $0.lastBranchType = request.branchType }
        var options: GroupWorkspaceOptions
        do {
            options = try await groupOptions(for: request, chosen: chosen)
            reservedName = try await reserveGroupName(options)
        } catch {
            return .failure(.unavailable(ErrorText.of(error)))
        }
        guard let name = reservedName else { return .failure(.unavailable("No free workspace name.")) }
        options.name = name
        nameCreating(pending.id, name)
        unsavedGroups.insert(options.id)
        do {
            let created = try await services.worktrees.createGroup(
                options,
                progress: { [weak self] copied in
                    Task { @MainActor in self?.noteCopyProgress(copied, of: pending.id) }
                },
                added: Self.hop(onAdded)
            )
            let model = await adoptGroup(created, options: options, request: request, pending: pending.id)
            // Listed now: the projects' stores list a worktree only once its name is no longer held, and its
            // setup runs only in a listed one.
            releaseWorkspaceName(name)
            reservedName = nil
            await setUpNewGroup(model, request: request)
            return .success(model)
        } catch {
            // Its id stays unsaved: a list read before the rollback may still name a worktree of it, even once
            // Try again made the same folder again.
            // Each project's list is read again before the card shows: one read while the worktrees were there
            // still holds the branch, and Try again would find it taken.
            for project in chosen {
                await projectStore(at: project.project.path)?.refreshGit()
            }
            return .failure(.refused(groupCreationError(error, options: options, request: request)))
        }
    }

    /// The projects a request takes, each once and in the root's order; the root's own first when the root
    /// is a repository, whether named or not.
    func chosenProjects(of request: NewWorkspaceRequest) -> [(project: RootProject, choice: GroupProject)] {
        let named = Dictionary(
            request.projects.map { (PathKey.normalized($0.projectRoot), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return repository.projects.compactMap { project in
            let key = PathKey.normalized(project.path)
            if let choice = named[key] { return (project, choice) }
            return project.isRoot ? (project, GroupProject(projectRoot: project.path)) : nil
        }
    }

    /// What the service needs to create the workspace of `request`.
    func groupOptions(
        for request: NewWorkspaceRequest,
        chosen: [(project: RootProject, choice: GroupProject)]
    ) async throws -> GroupWorkspaceOptions {
        let settings = app?.settings ?? Settings()
        var projects: [GroupProjectOptions] = []
        for (project, choice) in chosen {
            projects.append(
                GroupProjectOptions(
                    project: project.path,
                    layout: try await services.worktrees.layout(for: project.path, settings: settings),
                    base: choice.base ?? mainBranch(of: project.path),
                    preferences: app?.preferences(for: project.path) ?? ProjectPreferences(root: project.path),
                    parent: choice.parent,
                    parentBranch: choice.parentBranch
                )
            )
        }
        return GroupWorkspaceOptions(
            branch: Self.branch(for: request),
            root: project.root,
            layout: try await services.worktrees.groupLayout(
                for: project.root,
                isRepository: repository.isGit,
                settings: settings
            ),
            rootPreferences: app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root),
            projects: projects,
            allProjects: repository.projects.map(\.path),
            task: request.task,
            createdBy: request.createdBy,
            paneID: request.requester.pane,
            sessionID: request.requester.session
        )
    }

    /// The branch of a project's main checkout, as its store last read it: a new worktree's default base.
    private func mainBranch(of root: URL) -> String {
        if PathKey.normalized(root) == PathKey.normalized(project.root) { return main.branch ?? "HEAD" }
        let key = PathKey.normalized(root)
        return members.first { PathKey.normalized($0.project.root) == key }?.main.branch ?? "HEAD"
    }

    /// What is wrong with `branch` in the projects at `roots`, `nil` when every one can take it.
    func groupBranchProblem(_ branch: String, in roots: [URL]) async -> BranchNameProblem? {
        for root in roots {
            switch BranchNameProblem.check(branch, existing: await takenBranches(in: root)) {
            case .taken: return .takenIn(branch: branch, repository: root.standardizedFileURL.lastPathComponent)
            case let problem?: return problem
            case nil: continue
            }
        }
        return nil
    }

    /// Picks the next `ws-N` free in every project that no creation running alongside holds, and holds it.
    private func reserveGroupName(_ options: GroupWorkspaceOptions) async throws -> String? {
        for _ in 0..<100 {
            let releases = releasedWorkspaceNames
            let name = try await services.worktrees.nextFreeGroupName(in: options, excluding: reservedWorkspaceNames)
            // Re-check after await: a creation alongside may have reserved the same name meanwhile.
            if reserveWorkspaceName(name, readAt: releases) { return name }
        }
        return nil
    }

    /// Keeps the record and lists the workspace, its agent's task held until its setups ran, and shows what
    /// went wrong with its copies.
    ///
    /// - Returns: The workspace's row.
    private func adoptGroup(
        _ created: CreatedGroup,
        options: GroupWorkspaceOptions,
        request: NewWorkspaceRequest,
        pending: PendingWorkspace.ID
    ) async -> WorkspaceModel {
        // Read before anything changes: what follows lists the workspace in one go, as its setup is asked right after.
        var present: [String: Bool] = [:]
        if let app { present = await groupFolders(app, of: [self] + members) }
        // Resolved by the workspace's machine, as git there prints worktrees.
        let folder = created.folder
        let group = WorkspaceGroup(
            id: options.id,
            name: created.name,
            branch: created.branch,
            root: project.root,
            folder: folder,
            // Resolved like git prints worktrees, so the members' lists find them.
            members: options.orderedProjects.map { project in
                WorkspaceGroup.Member(
                    project: project.project,
                    worktree: WorkspaceGroup.memberFolder(of: project.project, root: options.root, in: folder),
                    base: project.base
                )
            },
            parent: request.parent,
            task: request.task,
            createdBy: request.createdBy
        )
        app?.keepGroup(group)
        unsavedGroups.remove(options.id)
        watch.noteWorkspacesChanged()
        // Nothing kept for an earlier workspace at this path belongs to this one.
        forgetEarlierWorkspace(at: folder)
        let model = adoptCreated(
            Workspace(name: created.name, path: folder, branch: created.branch, isMain: false),
            origin: Self.origin(of: request),
            ports: created.ports
        )
        model.groupID = group.id
        followRequesterSession(of: model)
        linkBacklogTask(of: request, to: model)
        creatingWorkspaces.removeAll { $0.id == pending }
        reportProblems(of: created)
        // A trial starts no agent: its runs answer `try_workspace_setup`.
        if !request.setupTrial { holdTask(of: request, for: model) }
        for member in members { member.watch.scheduleRefresh() }
        watch.scheduleRefresh()
        syncGroupModels(listed: nil, present: present)
        return model
    }

    /// Shows what the copies of a new workspace of several repositories did wrong; its projects' setups,
    /// which run after, show on its Setup failed strip.
    private func reportProblems(of created: CreatedGroup) {
        var problems: [String] = []
        if !created.root.failedCopies.isEmpty {
            problems.append("not copied: " + created.root.failedCopies.map(\.path).joined(separator: ", "))
        }
        for member in created.members {
            if let problem = Self.setupProblem(of: member) {
                problems.append("\(member.workspace.path.lastPathComponent): \(problem)")
            }
        }
        guard !problems.isEmpty else { return }
        notice = .failure(title: "\(created.name) created with problems", detail: problems.joined(separator: " · "))
    }

    /// Turns a failed creation into the card: who refused, what was removed again, what stays.
    private func groupCreationError(
        _ failure: GroupCreationError,
        options: GroupWorkspaceOptions,
        request: NewWorkspaceRequest
    ) -> WorkspaceCreationError {
        var card = Self.creationError(failure.error, name: options.name ?? "", agent: request.agent, request: request)
        let words = CreationFailureWords(failure, root: project.root, message: ErrorText.of(failure.error))
        card.explanation = words.explanation
        card.gitMessage = words.gitMessage
        if case .needsWorkspaceRoot = failure.error { return card }
        card.leftBehind = failure.leftBehind.compactMap(\.worktree)
        return card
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
        guard let project = repository.projects.first(where: { PathKey.normalized($0.path) == key }), !project.isRoot
        else { return .failure(.unavailable("\(root.lastPathComponent) is not a project of \(self.project.name).")) }
        guard group.member(of: project.path) == nil else {
            return .failure(.unavailable("\(project.name) is in \(workspace.name) already."))
        }
        // Before the first await: a second Add of the same project, or one into a workspace being merged or
        // deleted, is refused here; Delete in turn waits for the Add.
        if removals.finishingByUser.contains(PathKey.normalized(workspace.path)) {
            return .failure(.unavailable("\(workspace.name) is being merged or deleted. Try again when that is done."))
        }
        let adding = Self.addingKey(project.path, to: group.id)
        guard addingProjects.insert(adding).inserted else {
            return .failure(.unavailable("\(project.name) is being added to \(workspace.name)."))
        }
        defer { addingProjects.remove(adding) }
        let options: GroupProjectOptions
        do {
            options = GroupProjectOptions(
                project: project.path,
                layout: try await services.worktrees.layout(for: project.path, settings: app?.settings ?? Settings()),
                base: mainBranch(of: project.path),
                preferences: app?.preferences(for: project.path) ?? ProjectPreferences(root: project.path)
            )
        } catch {
            return .failure(.unavailable(ErrorText.of(error)))
        }
        let created: CreatedWorkspace
        do {
            let folderProjects = repository.projects.map(\.path)
            created = try await services.worktrees.addGroupProject(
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
            services.workspaceRuns.record(run, as: .setup, in: PathKey.normalized(created.workspace.path))
        }
        let key = PathKey.normalized(project.path)
        let member = members.first { PathKey.normalized($0.project.root) == key }
        // Re-check after await: the workspace may have gone meanwhile.
        guard var group = workspaceGroups.first(where: { $0.id == id }),
            workspaces.contains(where: { $0 === workspace }), workspaceGroup(of: workspace)?.id == id
        else {
            await app?.clearGroupID(of: created.workspace.path)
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
        app?.keepGroup(group)
        recordWorkspaceEvent(.projectAdded(name: project.name, workspace: PathKey.normalized(workspace.path)))
        if let problem = Self.setupProblem(of: created) {
            notice = .failure(title: "Added \(project.name) to \(workspace.name) with problems", detail: problem)
        } else {
            notice = addedProjectNotice(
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

    /// True while ``addProject(_:to:)`` adds a project to the workspace of several repositories `id`.
    func isAddingProject(to id: UUID) -> Bool {
        let prefix = Self.addingKey(nil, to: id)
        return addingProjects.contains { $0.hasPrefix(prefix) }
    }

    /// The key of `addingProjects` for an Add of the project at `root` to the workspace `id`; with no root,
    /// what every Add to that workspace starts with.
    private static func addingKey(_ root: URL?, to id: UUID) -> String {
        "\(id.uuidString) " + (root.map(PathKey.normalized) ?? "")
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
