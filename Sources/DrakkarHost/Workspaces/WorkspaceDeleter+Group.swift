import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The Delete of a workspace of several repositories: every project's worktree by the rules of its own repository and
// against its own base, then the folder, all into one trash batch, so one Undo brings the whole workspace back. A
// project whose removal stops keeps the folder and stays in the workspace.
extension WorkspaceDeleter {
    /// A Delete of a workspace of several repositories with its record as the host keeps it.
    struct GroupDelete: Sendable {
        var group: WorkspaceGroup
        var told: GroupDeleteTold
        /// Where each project's workspaces live, as the host knows it, by normalized project path: for a project the
        /// client told none of.
        var layouts: [String: WorktreeLayout]
        /// The subagent's copy of the workspace the Delete takes instead of it; `nil` for the workspace.
        var copy: Copy?

        /// A subagent's copy of a workspace of several repositories: one folder with a copy of each project, which goes
        /// as a whole, the record staying.
        struct Copy: Sendable {
            /// The copy's folder, where its subagent works.
            var folder: URL
            /// The copy of each project git lists, measured against the branch of the worktree it was made from.
            var members: [WorkspaceGroup.Member]
            /// The worktree each project's copy was made from, by normalized project path: `branch -d` asks its
            /// branch, as Clean up does.
            var madeFrom: [String: URL]
            /// Why the copy could not be read, which keeps it; `nil` once it was.
            var failure: String?
        }

        /// The worktrees the Delete takes: the projects' copies, or the workspace's own.
        var members: [WorkspaceGroup.Member] { copy?.members ?? group.members }
        /// The folder the Delete takes.
        var folder: URL { copy?.folder ?? group.folder }
    }

    /// What the removals of a Delete of a workspace of several repositories did.
    struct GroupRan: Sendable {
        var parts: [GroupRemoval.Part]
        var folder: GroupRemoval.Folder
        /// The projects that stayed, the folder with them.
        var kept: [WorkspaceGroup.Member]
    }

    // MARK: - Read

    /// Reads what the Delete of the workspace `delete` names takes.
    ///
    /// Each project's worktree, the root's own last, and without git in the root what else is in its folder. A project
    /// git no longer lists is left out: its record goes with the workspace.
    ///
    /// - Returns: What it read, or why it could not.
    func groupRead(_ delete: GroupDelete, agents: Agents) async -> Result<GroupRemovalRead, DeleteRefusal> {
        let group = delete.group
        let rootKey = PathKey.normalized(group.root)
        let tabs = await agents.tabFolders()
        var members: [GroupRemovalPart] = []
        var root: GroupRemovalPart?
        do {
            for member in delete.members {
                let told = delete.told.member(of: member.project)
                guard let layout = told?.layout ?? delete.layouts[PathKey.normalized(member.project)] else {
                    let name = member.project.standardizedFileURL.lastPathComponent
                    let reason = "Drakkar's host does not know where \(name)'s workspaces are."
                    return .failure(DeleteRefusal(reason: reason))
                }
                guard let part = try await groupPart(member, of: delete, layout: layout, tabs: tabs) else { continue }
                if PathKey.normalized(member.project) == rootKey {
                    root = part
                } else {
                    members.append(part)
                }
            }
        } catch {
            return .failure(DeleteRefusal(reason: Self.removalMessage(error)))
        }
        let keptFiles: [String]
        // A copy's folder holds only the projects' copies and links to the root's files.
        if delete.told.rootIsRepository || delete.copy != nil {
            keptFiles = []
        } else {
            do {
                keptFiles = try await self.keptFiles(in: group)
            } catch {
                return .failure(DeleteRefusal(reason: Self.message(of: error)))
            }
        }
        return .success(GroupRemovalRead(members: members, root: root, keptFiles: keptFiles))
    }

    /// Reads one project's worktree as the Delete would remove it; `nil` when git no longer lists it.
    private func groupPart(
        _ member: WorkspaceGroup.Member,
        of delete: GroupDelete,
        layout: WorktreeLayout,
        tabs: Set<String>
    ) async throws -> GroupRemovalPart? {
        let group = delete.group
        let told = delete.told.member(of: member.project)
        let key = PathKey.normalized(member.project)
        let project = member.project
        let preferences = told?.preferences ?? ProjectPreferences(root: project)
        let settings = settings
        let agentRegistry = agents
        let remover = remover
        var reader = RemovalReader(
            root: project,
            inventory: inventory,
            occupancy: occupancy,
            leftBehind: leftBehind,
            git: git,
            rootLinks: { paths, folder, root in await remover.rootLinks(among: paths, in: folder, root: root) },
            teardown: {
                let files = await settings.files(of: project, copyListFiles: agentRegistry.copyListFiles)
                return ProjectWorkspaceSettings.read(files, preferences: preferences, agents: agentRegistry).teardown
            },
            base: member.base
        )
        reader.tabPaths = tabs.union(told?.tabFolders ?? [])
        reader.runningSetups = told?.runningSetups ?? [:]
        reader.runningFullSetups = Set(told?.runningFullSetups ?? [])
        reader.agentTokens = Set(delete.told.agentTokens)
        // A squash took the workspace's tip, never a copy's.
        let mergedTip = delete.copy == nil ? told?.mergedTip : nil
        var snapshot: RemovalSnapshot
        do {
            snapshot = try await reader.snapshot(of: member.worktree, layout: layout, mergedTip: mergedTip)
        } catch RemovalReadError.notListed {
            return nil
        }
        // A root that is a repository has its window's teardown, which never runs for a workspace.
        if key == PathKey.normalized(group.root) { snapshot.teardown = nil }
        guard let removed = snapshot.targetMember else { return nil }
        // `branch -d` checks the main checkout's branch: a project wholly merged into a base the main checkout is not
        // on, or squashed at its tip, goes with `-D` at the tip that base holds, as a workspace's branch does.
        let squashed = mergedTip != nil && removed.head == mergedTip
        let main = snapshot.worktrees.first { $0.kind == .main }?.worktree.branch
        // A copy's work is measured against the worktree it was made from, whose branch `-d` asks (``Copy/madeFrom``).
        if delete.copy == nil, let main, member.base != main || squashed, removed.mergedIntoBase,
            removed.uniqueCommits == 0, let branch = removed.branch
        {
            snapshot.squashedAtTip = try await git.commitCount("\(main)..\(branch)", in: project) > 0
        }
        return GroupRemovalPart(projectRoot: project, base: member.base, snapshot: snapshot)
    }

    /// The files in the folder of a root without git that are neither a project's worktree, a link to the root nor
    /// Drakkar's copy of the root's files: its synced files, `.drakkar/` and the entries its copy list copied, while
    /// unchanged.
    private func keptFiles(in group: WorkspaceGroup) async throws -> [String] {
        let names = try await remover.groupFolderEntries(group.folder, root: group.root)
        let members = Set(group.members.map { $0.worktree.standardizedFileURL.lastPathComponent })
        let synced = await agentFiles.record(of: group.folder)?.roots ?? []
        // Drakkar's copies of the root's own files go with the folder, unless edited: a synced file's edits are settled
        // in Review, an edited copy is someone's work and keeps the folder.
        let own = Set(
            [".DS_Store", DrakkarFolder.name, PlainRootCopies.notesName]
                + agents.fileSets.flatMap(\.roots)
                + synced.map { String($0.prefix { $0 != "/" }) }
                + (await remover.unchangedRootCopies(in: group.folder))
        )
        return names.filter { !own.contains($0) && !members.contains($0) }
    }

    /// Why an agent's Delete of the workspace `group` keeps it by what was read: what the Delete dialog would ask the
    /// user about, and synced files with edits not carried in its folders; `nil` when nothing does.
    func groupAgentRefusal(_ read: GroupRemovalRead, of group: WorkspaceGroup, choice: RemovalChoice) async -> String? {
        if let reason = read.agentRefusal(choice) { return reason }
        let folders = [group.folder] + group.members.map(\.worktree)
        var edits: [AgentFileEdits] = []
        for folder in Set(folders.map(\.standardizedFileURL)) {
            edits.append(await AgentFileEdits.uncarried(at: folder, in: agentFiles))
        }
        return GroupRemovalRead.agentFilesRefusal(edits)
    }

    // MARK: - Run

    /// Runs the plans of a Delete of a workspace of several repositories once the clients retired the tabs of its
    /// folders: the projects first, then, once every one went, the folder and the root's own worktree.
    ///
    /// - Parameters:
    ///   - delete: The Delete.
    ///   - read: What it read.
    ///   - plans: Every project's steps, planned from `read` with `choice`.
    ///   - choice: What the user confirmed and what happens to the branches.
    ///   - undo: How long the client offers Undo; `nil` for the keeper's own.
    ///   - retire: Asks the clients to retire the tabs of the folders before they go; returns why one keeps the
    ///     workspace, `nil` once they retired.
    /// - Returns: What the removals did and the batch they trashed into, or why the workspace stays.
    func runGroup(  // swiftlint:disable:this function_parameter_count
        _ delete: GroupDelete,
        read: GroupRemovalRead,
        plans: [[RemovalStep]],
        choice: RemovalChoice,
        undo: Duration?,
        retire: @Sendable (_ folders: [URL], _ batch: UUID) async -> String?
    ) async -> Result<(ran: GroupRan, batch: UUID), DeleteRefusal> {
        let group = delete.group
        let batch = UUID()
        // The agent runs in the folder and writes into every project: none may run while one goes.
        let folders = read.removals.flatMap(\.snapshot.members).map(\.path) + [group.folder]
        if let kept = await retire(folders, batch) { return .failure(DeleteRefusal(reason: kept)) }
        var ran = GroupRan(parts: [], folder: .kept, kept: [])
        for (removal, steps) in zip(read.members, plans) {
            let result = await removeGroupPart(removal, steps: steps, choice: choice, of: delete, batch: batch, undo)
            ran.parts.append(
                GroupRemoval.Part(projectRoot: removal.projectRoot, base: removal.base, result: result, isRoot: false)
            )
            if result.failedToRemove, let member = group.member(of: removal.projectRoot) { ran.kept.append(member) }
        }
        if ran.kept.isEmpty {
            let rootPlan = read.root == nil ? nil : plans.last
            let folder = await removeGroupFolder(delete, root: read.root, plan: rootPlan, choice: choice, batch, undo)
            ran.folder = folder.folder
            if let part = folder.root { ran.parts.append(part) }
        }
        return .success((ran, batch))
    }

    /// Runs the plan of one project's worktree into the trash batch `batch`, and hands what it trashed to the keeper.
    ///
    /// A branch `choice` deletes with `-D` only because its tip was verified in its base goes at the purge only while
    /// that base still holds it.
    private func removeGroupPart(  // swiftlint:disable:this function_parameter_count
        _ removal: GroupRemovalPart,
        steps: [RemovalStep],
        choice: RemovalChoice,
        of delete: GroupDelete,
        batch: UUID,
        _ undo: Duration?
    ) async -> RemovalResult {
        let group = delete.group
        let told = delete.told.member(of: removal.projectRoot)
        _ = await stopLeftBehind(in: removal.snapshot, tokens: delete.told.agentTokens)
        // The folder is `<location>/<root key>/<name>`: the trash goes in the location, as every workspace's.
        let location = group.folder.deletingLastPathComponent().deletingLastPathComponent()
        let verifiedIn = removal.snapshot.forcesVerifiedTip(choice) ? removal.base : nil
        var trash = TrashRequest(
            root: location,
            batch: batch,
            mergedInto: verifiedIn,
            branchTips: removal.snapshot.branchTips
        )
        trash.workspaceName = told?.toolName
        let result = await remover.remove(
            plan: steps,
            in: removal.projectRoot,
            preferences: told?.preferences ?? ProjectPreferences(root: removal.projectRoot),
            trash: trash,
            projects: group.projectNames(in: delete.told.rootProjects)
        )
        await self.trash.keep(result.trashed, batch: batch, undo: undo)
        return result
    }

    /// Removes the folder once every project's worktree went: the root's own worktree through its plan, or, without git
    /// in the root, the links to the root and the folder when nothing else is left in it.
    ///
    /// - Returns: What became of the folder, with the root's own removal when it ran.
    private func removeGroupFolder(  // swiftlint:disable:this function_parameter_count
        _ delete: GroupDelete,
        root: GroupRemovalPart?,
        plan: [RemovalStep]?,
        choice: RemovalChoice,
        _ batch: UUID,
        _ undo: Duration?
    ) async -> (folder: GroupRemoval.Folder, root: GroupRemoval.Part?) {
        let group = delete.group
        // Drakkar's links are no work of anyone's: they go before git checks the folder, and come back with it.
        do {
            try await remover.unlinkRootFiles(group.root, in: group.folder)
        } catch {
            return (.notUnlinked(Self.message(of: error)), nil)
        }
        guard let root, let plan else {
            do {
                // Drakkar's own copies of the root's synced files and `.drakkar/workspace/` go too, unless they hold
                // edits.
                if !(await AgentFileEdits.uncarried(at: group.folder, in: agentFiles)).keepsCopy {
                    let roots = await agentFiles.record(of: group.folder)?.roots ?? []
                    try await ownFolders.removeOwnRootCopies(in: group.folder, roots: roots)
                }
                return (.emptied(gone: try await remover.removeGroupFolderIfEmpty(group.folder)), nil)
            } catch {
                return (.failed(Self.message(of: error)), nil)
            }
        }
        let result = await removeGroupPart(root, steps: plan, choice: choice, of: delete, batch: batch, undo)
        if result.failedToRemove { await linkRootFilesAgain(of: delete) }
        let part = GroupRemoval.Part(projectRoot: root.projectRoot, base: root.base, result: result, isRoot: true)
        return (.root, part)
    }

    /// Puts back the links to the root's files in the folder of the workspace, which stayed.
    private func linkRootFilesAgain(of delete: GroupDelete) async {
        let group = delete.group
        let location = group.folder.deletingLastPathComponent().deletingLastPathComponent()
        do {
            _ = try await ownFolders.linkRootFiles(
                group.root,
                into: group.folder,
                leaving: delete.told.rootProjects + [location],
                preferences: delete.told.rootPreferences
            )
        } catch {
            log.error("Linking the root's files again failed", detail: Self.message(of: error))
        }
    }
}
