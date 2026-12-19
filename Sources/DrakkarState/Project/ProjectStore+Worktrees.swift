import DrakkarModel
import DrakkarServices
import Foundation

/// The lists of copies a refresh builds before the store takes them.
private struct CopyLists {
    var workspaces: [WorkspaceModel] = []
    var agents: [URL: [WorkspaceModel]] = [:]
    var external: [WorkspaceModel] = []

    mutating func add(_ model: WorkspaceModel, parent: URL) {
        switch model.kind {
        case .agent: agents[parent, default: []].append(model)
        case .external: external.append(model)
        case .main, .workspace, .inRepositoryWorkspace: workspaces.append(model)
        }
    }
}

extension ProjectStore {
    // MARK: - Lists

    /// Brings the workspaces, agents' copies and external worktrees in line with a fresh inventory.
    ///
    /// Known models are kept, with their tabs, names and counts. A copy git no longer lists, or whose
    /// folder is gone, turns missing while it has tabs, so its agents keep running until Forget; without
    /// tabs it leaves the list. A new subagent's copy stays out until its marker names the tab it goes under
    /// (``markerWaitStart(of:isKnown:firstListing:)``).
    func adopt(_ inventory: Inventory) {
        let present = presentWorkspaces
        defer { tellWorkspacesLost(present: present) }
        let before = self.inventory
        self.inventory = inventory
        let projectKey = PathKey.normalized(project.root)
        let entries = inventory.entries.filter { entry in
            // The checkout the project was opened from may itself be a linked worktree.
            entry.kind != .main && PathKey.normalized(entry.worktree.path) != projectKey
                && !isOthersGroupWorktree(entry)
        }
        let known = Dictionary(
            copies.map { (PathKey.normalized($0.path), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let savedNames = app?.preferences(for: project.root).workspaceNames ?? [:]
        var lists = CopyLists()
        // Workspaces first: agents' copies are placed under them.
        for entry in entries.filter({ $0.kind == .workspace || $0.kind == .inRepositoryWorkspace }) {
            if let model = listedModel(for: entry, parent: nil, known: known, savedNames: savedNames) {
                lists.add(model, parent: main.path)
            }
        }
        var awaitingMarker: [String: ContinuousClock.Instant] = [:]
        for entry in entries where entry.kind != .workspace && entry.kind != .inRepositoryWorkspace {
            let key = PathKey.normalized(entry.worktree.path)
            if let since = markerWaitStart(of: entry, isKnown: known[key] != nil, firstListing: before == nil) {
                awaitingMarker[key] = since
                if .now < since + markerWait { continue }
            }
            let parent = displayParent(of: entry, in: inventory, workspaces: lists.workspaces)
            let shownParent: URL? = if case .agent = entry.kind { parent } else { nil }
            if let model = listedModel(for: entry, parent: shownParent, known: known, savedNames: savedNames) {
                lists.add(model, parent: parent)
            }
        }
        copiesAwaitingMarker = awaitingMarker
        // Copies git stopped listing stay where they were while they have tabs.
        let listed = Set(entries.map { PathKey.normalized($0.worktree.path) })
        for model in copies where !listed.contains(PathKey.normalized(model.path)) && !tabs(for: model).isEmpty {
            model.markMissing()
            lists.add(model, parent: model.parentPath ?? main.path)
        }
        lists.workspaces = keepingOrder(lists.workspaces)
        publish(lists)
        recheckCopiesHolding(goneFrom: before, listed: listed)
        placeUnplacedLayouts(listed: listed)
        watchFilter = eventFilter(for: inventory)
        forgetGoneNames(savedNames, keeping: Set(workspaces.map { PathKey.normalized($0.path) }))
    }

    /// Returns the model for a listed worktree, the known one updated or a new one; `nil` when its folder
    /// is gone and nothing runs there.
    private func listedModel(
        for entry: ClassifiedWorktree,
        parent: URL?,
        known: [String: WorkspaceModel],
        savedNames: [String: String]
    ) -> WorkspaceModel? {
        let key = PathKey.normalized(entry.worktree.path)
        let availability: WorkspaceAvailability = entry.worktree.isPrunable ? .missing : .present
        let model: WorkspaceModel
        if let existing = known[key] {
            model = existing
        } else {
            // A folder that is already gone when first seen has no tabs to keep; one still being
            // created keeps its "creating…" row until its creation adopts it.
            guard availability == .present, !isBeingCreated(entry) else { return nil }
            model = WorkspaceModel(
                path: entry.worktree.path,
                isMain: false,
                branch: entry.worktree.branch,
                // A project of a workspace of several repositories lives in `<name>/<project>`: the marker keeps
                // its name.
                folderName: entry.marker?.name ?? entry.worktree.path.lastPathComponent,
                kind: entry.kind
            )
            if entry.kind == .workspace || entry.kind == .inRepositoryWorkspace { model.rename(savedNames[key]) }
        }
        // A missing row stays while a tab or an Inbox point needs it: only its Forget lets the point go.
        if availability == .missing, tabs(for: model).isEmpty,
            (owner ?? self).app?.inbox.takesPoint(workspace: key) != true
        {
            return nil
        }
        model.update(from: entry, parent: parent, availability: availability)
        return model
    }

    /// True for a workspace whose creation, here or in another project of a folder, still copies files or runs
    /// its setup: its `ws-N` is still reserved.
    private func isBeingCreated(_ entry: ClassifiedWorktree) -> Bool {
        guard entry.kind == .workspace || entry.kind == .inRepositoryWorkspace else { return false }
        return reservedWorkspaceNames.contains(entry.marker?.name ?? entry.worktree.path.lastPathComponent)
    }

    /// Returns the workspaces with the known ones in their old places and new ones after them, in git's order.
    private func keepingOrder(_ next: [WorkspaceModel]) -> [WorkspaceModel] {
        let old = Dictionary(workspaces.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { first, _ in first })
        return next.enumerated()
            .sorted { lhs, rhs in
                (old[lhs.element.path] ?? workspaces.count + lhs.offset)
                    < (old[rhs.element.path] ?? workspaces.count + rhs.offset)
            }
            .map(\.element)
    }

    /// Takes the new lists, leaving the observed properties alone where nothing changed.
    private func publish(_ lists: CopyLists) {
        if lists.workspaces.map(\.path) != workspaces.map(\.path) {
            let kept = Set(lists.workspaces.map { PathKey.normalized($0.path) })
            let gone = workspaces.filter { !kept.contains(PathKey.normalized($0.path)) }
            workspaces = lists.workspaces
            for workspace in gone { forgetWorkspaceState(at: workspace.path) }
        }
        let listed = Set(
            (lists.workspaces + lists.agents.values.joined() + lists.external).map { PathKey.normalized($0.path) }
        )
        let otherCopiesGone = (agentWorktrees.values.joined() + externalWorktrees).filter {
            !listed.contains(PathKey.normalized($0.path))
        }
        if lists.agents.mapValues({ $0.map(\.path) }) != agentWorktrees.mapValues({ $0.map(\.path) }) {
            agentWorktrees = lists.agents
        }
        if lists.external.map(\.path) != externalWorktrees.map(\.path) {
            externalWorktrees = lists.external
        }
        for copy in otherCopiesGone { files?.languages.stopLanguageServers(in: copy.path) }
        rebuildWorkspaceTree()
        copiesWereListed = true
        askStore?.copiesListed()
    }

    /// Adds a workspace that was just created, before the next refresh lists it.
    ///
    /// - Parameters:
    ///   - created: The workspace; its name is its folder name.
    ///   - origin: Its parent, task and creator, as its marker has them; `nil` keeps what is known.
    ///   - ports: Its block of ports, as its marker has it.
    /// - Returns: The workspace's row model.
    @discardableResult
    func adoptCreated(
        _ created: Workspace,
        origin: WorkspaceOrigin? = nil,
        ports: PortBlock? = nil
    ) -> WorkspaceModel {
        let key = PathKey.normalized(created.path)
        let index = workspaces.firstIndex { PathKey.normalized($0.path) == key }
        // A refresh may have listed it already; a model of a removed workspace at the same path is
        // left over and gives way, its branch and merge state not this one's.
        if let index, workspaces[index].availability == .present, workspaces[index].branch == created.branch {
            let known = workspaces[index]
            if let ports { known.update(ports: ports) }
            if let origin { known.update(origin: origin) }
            rebuildWorkspaceTree()
            return known
        }
        let model = WorkspaceModel(
            path: created.path,
            isMain: false,
            branch: created.branch,
            folderName: created.name
        )
        model.update(ports: ports)
        if let origin { model.update(origin: origin) }
        if let index {
            workspaces[index] = model
        } else {
            workspaces.append(model)
        }
        rebuildWorkspaceTree()
        return model
    }

    /// Renames the branch checked out in `copy` (`git branch -m`) and everything that names it.
    ///
    /// The marker follows the new name, so the copy stays on its own branch: a merged
    /// agent child is still removed by itself and a subagent's copy still cleaned up. A marker that
    /// cannot be written costs only that, and is logged.
    ///
    /// - Parameters:
    ///   - copy: The workspace whose branch is renamed.
    ///   - current: The branch's name now.
    ///   - branch: Its new name.
    /// - Throws: `GitError` when git refuses the rename.
    package func renameBranch(of copy: WorkspaceModel, from current: String, to branch: String) async throws {
        try await services.git.renameBranch(current, to: branch, in: copy.path)
        // A git refresh that listed worktrees before the rename would put the old name back.
        workspaceGeneration += 1
        copy.update(branch: branch)
        do {
            try await services.worktrees.renameMarkerBranch(current, to: branch, of: copy.path)
        } catch {
            Self.log.error("Renaming a marker's branch failed", error: error)
        }
        // Again after the marker's write: a list read during it holds the old marker.
        workspaceGeneration += 1
        scheduleRefresh()
    }

    /// Notes that worktrees of this project were just removed.
    ///
    /// A git refresh that listed worktrees before the removal and finishes after the one that follows
    /// it would bring the removed rows back, so its list is dropped.
    func noteWorkspaceRemoved() {
        workspaceGeneration += 1
    }

    // MARK: - Child workspaces

    /// The workspaces shown at the top of the list: every one whose parent is not listed.
    package var topLevelWorkspaces: [WorkspaceModel] {
        workspaces.filter { $0.parentPath == nil }
    }

    /// The child workspaces of `workspace`, in list order; empty for the main checkout and a copy without any.
    package func children(of workspace: WorkspaceModel) -> [WorkspaceModel] {
        childWorkspaces[workspace.path] ?? []
    }

    /// Every workspace in tree order, each child right under its parent, with its depth: 0 for a
    /// top-level one, 1 for its child.
    package var workspaceTree: [(workspace: WorkspaceModel, depth: Int)] {
        var tree: [(workspace: WorkspaceModel, depth: Int)] = []
        var seen = Set<ObjectIdentifier>()
        func add(_ workspace: WorkspaceModel, depth: Int) {
            guard seen.insert(ObjectIdentifier(workspace)).inserted else { return }
            tree.append((workspace, depth))
            children(of: workspace).forEach { add($0, depth: depth + 1) }
        }
        topLevelWorkspaces.forEach { add($0, depth: 0) }
        return tree
    }

    /// The listed copy `copy` is compared with and merged into: an agent's copy's parent, or a child
    /// workspace's parent workspace while its folder is there; `nil` for any other copy.
    ///
    /// The one answer to "who is my parent": Review's base, the counts and ``mergeTarget(of:)`` ask it.
    package func parentWorkspace(of copy: WorkspaceModel) -> WorkspaceModel? {
        guard let parentPath = copy.parentPath else { return nil }
        let key = PathKey.normalized(parentPath)
        let parent = ([main] + workspaces).first { PathKey.normalized($0.path) == key }
        // A missing parent keeps its row while it has tabs, but there is nothing to merge into.
        if copy.isWorkspace, parent?.availability != .present { return nil }
        return parent
    }

    /// Puts each workspace under the parent its marker names while that parent is listed; one whose
    /// parent is gone, or the main checkout, is top-level.
    func rebuildWorkspaceTree() {
        let byKey = Dictionary(
            workspaces.map { (PathKey.normalized($0.path), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var tree: [URL: [WorkspaceModel]] = [:]
        for workspace in workspaces {
            let parent = listedParent(of: workspace, in: byKey)
            workspace.update(parentPath: parent?.path)
            if let parent { tree[parent.path, default: []].append(workspace) }
        }
        if tree.mapValues({ $0.map(\.path) }) != childWorkspaces.mapValues({ $0.map(\.path) }) {
            childWorkspaces = tree
        }
    }

    /// The listed workspace the marker of `workspace` names as its parent; `nil` when it is gone or
    /// the parents run in a loop.
    ///
    /// A marker that keeps its parent's id takes only the workspace with that marker id at the path: a
    /// workspace made there after the parent was deleted is another task, and the child is top-level.
    /// Older markers go by the path alone.
    private func listedParent(of workspace: WorkspaceModel, in byKey: [String: WorkspaceModel]) -> WorkspaceModel? {
        let ownKey = PathKey.normalized(workspace.path)
        guard let declared = workspace.markerParent.map(PathKey.normalized), declared != ownKey,
            let parent = byKey[declared]
        else { return nil }
        if let parentID = workspace.markerParentID, parent.markerID != parentID { return nil }
        // Bounded: markers are files on disk and may name each other.
        var current: WorkspaceModel? = parent
        for _ in 0..<byKey.count {
            guard let step = current?.markerParent.map(PathKey.normalized) else { return parent }
            if step == ownKey { return nil }
            current = byKey[step]
        }
        return parent
    }

    /// Returns the path of the copy an agent's copy is shown under: the main checkout or a workspace.
    ///
    /// A copy nested in another agent's copy goes up to that copy's parent, or straight to the root its
    /// marker names: the copy it was made in may be gone.
    private func displayParent(
        of entry: ClassifiedWorktree,
        in inventory: Inventory,
        workspaces: [WorkspaceModel]
    ) -> URL {
        let keys = Set(workspaces.map { PathKey.normalized($0.path) })
        guard let parent = inventory.copyParent(of: entry, root: project.root, workspaces: keys) else {
            return main.path
        }
        let key = PathKey.normalized(parent)
        return workspaces.first { PathKey.normalized($0.path) == key }?.path ?? main.path
    }

    /// Forgets the saved names of workspace folders that are gone, under the folders workspaces go to.
    ///
    /// A name saved for a folder that is gone would pass to the next workspace made there. Names under
    /// another workspaces folder (Settings changed) are kept for when it comes back, and so are those of
    /// workspaces in the trash, for their Undo.
    ///
    /// - Parameter purged: The folders the trash purged, wherever they are: only their names go. `nil` for every
    ///   folder under the workspaces folders.
    func forgetGoneNames(_ savedNames: [String: String], keeping present: Set<String>, purged: Set<String>? = nil) {
        let isCandidate: (String) -> Bool
        if let purged {
            isCandidate = { purged.contains($0) }
        } else {
            guard let layout = worktreeLayout else { return }
            let folders = [
                project.root.appending(path: layout.inRepositoryFolder, directoryHint: .isDirectory),
                layout.workspacesFolder(project: project.root),
            ]
            .map(PathKey.normalized)
            isCandidate = { key in folders.contains { PathKey.isStrictlyInside(key, $0) } }
        }
        let trash = app?.trash
        let gone = savedNames.keys.filter { key in
            isCandidate(key) && !present.contains(key) && trash?.keepsWorkspace(at: key) != true
        }
        guard !gone.isEmpty else { return }
        updatePreferences { entry in
            for key in gone { entry.workspaceNames[key] = nil }
        }
    }

    /// Returns the paths of the worktrees nested in `copy`, relative to it.
    func nested(in inventory: Inventory, of copy: URL) -> [String] {
        let key = PathKey.normalized(copy)
        return inventory.nestedByCopy.first { PathKey.normalized($0.key) == key }?.value ?? []
    }

    private func entry(at path: URL) -> ClassifiedWorktree? {
        let key = PathKey.normalized(path)
        return inventory?.entries.first { PathKey.normalized($0.worktree.path) == key }
    }

    // MARK: - Counts

    /// Reads the line counts of every copy: workspaces since their fork from the main branch (child
    /// workspaces from their parent's branch), agents' copies against their parent's branch, external
    /// worktrees against the main branch.
    ///
    /// One `git diff --numstat` per copy; agents' copies also get what they hold read again
    /// (``refreshWork(of:refs:)``), what keeps them busy only by ``refreshBusy(workRead:)``.
    ///
    /// - Returns: The agents' copies whose work it read.
    @discardableResult
    func refreshCounts() async -> Set<ObjectIdentifier> {
        await refreshCounts(of: copies.filter { $0.availability == .present })
    }

    /// Reads the line counts of `copies`, a few at once, with the refs listed once for all of them.
    ///
    /// - Returns: The agents' copies whose work it read.
    @discardableResult
    func refreshCounts(of copies: [WorkspaceModel]) async -> Set<ObjectIdentifier> {
        let agents = Set(agentWorktrees.values.joined().map(ObjectIdentifier.init))
        let refs = copies.contains { agents.contains(ObjectIdentifier($0)) } ? await readCopyRefs() : nil
        return await forEachCopy(copies) { copy in await self.refreshCounts(of: copy, refs: refs) }
    }

    /// Reads the line counts of one copy against what it is measured by; a missing copy is skipped.
    ///
    /// - Parameters:
    ///   - copy: The copy.
    ///   - refs: The refs listed for the pass; `nil` lists them for this copy alone.
    /// - Returns: True when it read the work of an agent's copy.
    @discardableResult
    func refreshCounts(of copy: WorkspaceModel, refs: CopyRefs? = nil) async -> Bool {
        guard copy.availability == .present else { return false }
        var readWork = false
        if workspaces.contains(where: { $0 === copy }) {
            guard await updateCounts(of: copy, base: defaultBase(of: copy)) else { return false }
            await forgetMergeIfMoved(copy)
        } else if let parentPath = agentWorktrees.first(where: { $0.value.contains { $0 === copy } })?.key {
            await updateCounts(of: copy, base: countBase(of: parentPath))
            let shared: CopyRefs
            if let refs { shared = refs } else { shared = await readCopyRefs() }
            let commits = await refreshWork(of: copy, refs: shared)
            readWork = true
            if let commits { scheduleRemovalCheck(of: copy, at: commits) }
        } else if externalWorktrees.contains(where: { $0 === copy }) {
            await updateCounts(of: copy, base: main.branch ?? "HEAD")
        }
        scheduleMergeChecks(after: [copy])
        scheduleAgentFileChecks(after: [copy])
        return readWork
    }

    /// The branch a copy is measured against by default: the branch a workspace merges into
    /// (``mergeTarget(of:)``) when it is not the main checkout's, else the main checkout's.
    package func defaultBase(of copy: WorkspaceModel) -> String {
        if copy.isWorkspace {
            let target = mergeTarget(of: copy)
            if !target.isMainCheckout { return target.branch }
        }
        return main.branch ?? "HEAD"
    }

    /// Returns false when the counts could not be read or the copy left the lists meanwhile.
    @discardableResult
    private func updateCounts(of copy: WorkspaceModel, base: String) async -> Bool {
        let stats: [DiffStat]
        do {
            stats = try await services.git.numstat(.sinceMergeBase(base: base), paths: [], in: copy.path)
        } catch {
            // One broken worktree must not hide the counts of the others.
            Self.log.error("Worktree counts failed", error: error)
            return false
        }
        // Re-check after await: the copy may have been removed meanwhile.
        guard copies.contains(where: { $0 === copy }) else { return false }
        copy.update(additions: stats.additionsTotal, deletions: stats.deletionsTotal, files: stats.count)
        if copy.isWorkspace {
            // A failed count leaves the buttons offered: git then explains itself when they run.
            let ahead = try? await services.git.commitCount("\(base)..HEAD", in: copy.path)
            // New files are not in the line counts, yet they are what "Commit first" asks for; Drakkar's
            // tools report these files too.
            let inside = inventory.map { nested(in: $0, of: copy.path) } ?? []
            let read = try? await services.git.status(in: copy.path)
            let status = read?.excluding(nested: inside)
            let operation = await stoppedOperation(in: copy, status: read)
            // Re-check after await: the copy may have been removed meanwhile.
            guard copies.contains(where: { $0 === copy }) else { return false }
            copy.update(commitsAhead: ahead)
            copy.update(uncommitted: status?.changes.count)
            copy.update(operation: operation)
            if let ahead, let head = status?.head, base == mergeTarget(of: copy).branch {
                noteMergeOutside(copy, ahead: ahead, head: head, target: base)
            } else {
                copy.noteAhead(at: nil)
            }
        }
        return true
    }

    /// The merge or rebase stopped in the workspace `copy`, read with its `status`; the one known before
    /// when it cannot be read.
    private func stoppedOperation(in copy: WorkspaceModel, status: StatusSnapshot?) async -> GitOperation? {
        guard let status else { return copy.stoppedOperation }
        do {
            return try await services.git.operationInProgress(in: copy.path, status: status)
        } catch {
            Self.log.error("Reading a workspace's stop failed", error: error)
            return copy.stoppedOperation
        }
    }

    /// Marks `copy` merged when `target`, the branch it merges into, took the commit it was ahead at.
    ///
    /// That is a merge from a terminal or by its agent. A branch reset back to its target moved its
    /// head, so it says "No commits yet" instead.
    private func noteMergeOutside(_ copy: WorkspaceModel, ahead: Int, head: String, target: String) {
        if ahead > 0 {
            copy.noteAhead(at: (head, target))
            return
        }
        // Drakkar's own Merge holds it: that merge tells the backlog, with the commit it made in the target.
        guard !finishingByUser.contains(PathKey.normalized(copy.path)) else { return }
        if let seen = copy.aheadTip, seen == (head, target), !copy.isMerged {
            copy.markMerged(tip: head)
            noteMergedInBacklog(copy, commit: copy.mergeCommit)
        }
        copy.noteAhead(at: nil)
    }

    /// The branch a copy is compared with when it has a parent: the parent's branch, or the commit it
    /// is on when detached.
    func countBase(of parentPath: URL) -> String {
        if let branch = workspace(at: parentPath)?.branch { return branch }
        return entry(at: parentPath)?.worktree.head ?? "HEAD"
    }

    // MARK: - Busy

    /// Checks what keeps each agent's copy and external worktree busy and reads the work they hold.
    ///
    /// The sidebar calls it when it opens a `⑂ agent worktrees` row or the EXTERNAL group, and before
    /// Delete. It walks every process of the user, so it does not run with each refresh; a copy a process
    /// keeps busy is checked again by itself once that process exits (``watchBusyProcesses()``).
    ///
    /// - Parameter workRead: Copies whose work the caller has just read, by identity: only what keeps
    ///   them busy is checked.
    package func refreshBusy(workRead: Set<ObjectIdentifier> = []) async {
        let checked = (agentWorktrees.values.flatMap(\.self) + externalWorktrees).filter {
            $0.availability == .present
        }
        await refreshBusy(of: checked, workRead: workRead)
        watchBusyProcesses()
    }

    /// Checks what keeps `checked` busy and reads the work they hold, but for the copies in `workRead`.
    private func refreshBusy(of checked: [WorkspaceModel], workRead: Set<ObjectIdentifier> = []) async {
        let entries = checked.compactMap { entry(at: $0.path) }
        guard !entries.isEmpty else { return }
        let found = await services.occupancy.busyReasons(of: entries)
        let reasons = Dictionary(found.map { (PathKey.normalized($0.key), $0.value) }, uniquingKeysWith: +)
        let unread = checked.filter { !workRead.contains(ObjectIdentifier($0)) }
        var works: [ObjectIdentifier: (work: CopyWork, commits: CopyCommits?)] = [:]
        var refsRead = 0
        if !unread.isEmpty {
            let refs = await readCopyRefs()
            refsRead = refs.number
            for copy in unread {
                // A failed read leaves the state to the line counts alone.
                works[ObjectIdentifier(copy)] = await readWork(of: copy, refs: refs) ?? (CopyWork(), nil)
            }
        }
        for copy in checked {
            // Re-check after await: the copy may have been removed meanwhile.
            guard copies.contains(where: { $0 === copy }) else { continue }
            var busy = reasons[PathKey.normalized(copy.path)] ?? []
            if !tabs(for: copy).isEmpty { busy.append(.drakkarTab) }
            guard let (work, commits) = works[ObjectIdentifier(copy)], refsRead >= copy.workRefsRead else {
                copy.update(busy: busy)
                continue
            }
            copy.workRefsRead = refsRead
            copy.update(busy: busy, uncommitted: work.uncommitted, uniqueCommits: work.uniqueCommits)
            if copy.copyState != nil { copy.update(agentWork: work) }
            // This read may have overtaken a refresh's, which then sent nothing to the removal check.
            if let commits { scheduleRemovalCheck(of: copy, at: commits) }
        }
    }

    /// Checks every ``AppStore/busyProcessCheckInterval`` whether the processes that keep copies busy
    /// still run, while any does; a copy none of whose processes runs any more is checked again by itself,
    /// and a subagent's copy then goes through the removal check like any other.
    ///
    /// A process exits without telling anyone, such as a test an agent left stopped in its copy and the
    /// user killed: its copy would say `working` until its row opened again.
    func watchBusyProcesses() {
        guard busyProcessWatch == nil, !isClosed, !processBusyCopies.isEmpty else { return }
        busyProcessWatch = Task { [weak self] in
            // Pids already found gone: a copy that still names only these is not checked again for them.
            var gone: Set<Int32> = []
            while let interval = self?.app?.busyProcessCheckInterval {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                let watched = processBusyCopies.filter { !$0.pids.isSubset(of: gone) }
                guard !watched.isEmpty else { break }
                let pids = watched.reduce(into: Set<Int32>()) { $0.formUnion($1.pids) }
                let running = await services.occupancy.runningProcesses(among: pids)
                // Re-check after await: the project may have closed.
                guard !Task.isCancelled else { return }
                gone.formUnion(pids.subtracting(running))
                let freed = watched.filter { $0.pids.isDisjoint(with: running) }.map(\.copy)
                guard !freed.isEmpty else { continue }
                await refreshBusy(of: freed)
                guard !Task.isCancelled else { return }
                scheduleSubagentCopyChecks(of: freed)
            }
            self?.busyProcessWatch = nil
        }
    }

    /// The present agents' copies and external worktrees that processes keep busy, as last checked, with
    /// the pids of those processes.
    private var processBusyCopies: [(copy: WorkspaceModel, pids: Set<Int32>)] {
        (agentWorktrees.values.flatMap(\.self) + externalWorktrees).compactMap { copy in
            guard copy.availability == .present else { return nil }
            let pids = Set(
                (copy.busyReasons ?? []).compactMap { reason -> Int32? in
                    guard case .process(let pid, _) = reason else { return nil }
                    return pid
                }
            )
            return pids.isEmpty ? nil : (copy, pids)
        }
    }

    /// Reads again what an agent's copy holds that its parent lacks, without what keeps it busy.
    ///
    /// Its parent's branch moving takes its commits in or leaves them out, whoever moved it: Merge,
    /// an agent, or git in a terminal. Its row's state follows.
    ///
    /// A failed read keeps what the last one found: it comes with every refresh. So does work read with
    /// refs listed before those of the work shown: overlapping refreshes may end in any order.
    ///
    /// - Returns: The commits of the copy and of its parent's branch the work was read at; `nil` when it
    ///   kept what it had.
    private func refreshWork(of copy: WorkspaceModel, refs: CopyRefs) async -> CopyCommits? {
        let read = await readWork(of: copy, refs: refs)
        // Re-check after await: the copy may have been removed meanwhile.
        guard let read, copies.contains(where: { $0 === copy }), refs.number >= copy.workRefsRead else { return nil }
        copy.workRefsRead = refs.number
        copy.update(uncommitted: read.work.uncommitted)
        copy.update(uniqueCommits: read.work.uniqueCommits)
        copy.update(agentWork: read.work)
        return read.commits
    }

    /// Checks which agents' copies hold work that quitting Drakkar would stop: a process its tabs run
    /// or a live lock of an agent they run.
    ///
    /// A copy with a Drakkar tab is left out: the quit confirmation names its agents. So is everyone
    /// else's work, which goes on after Drakkar quits.
    func checkCopiesStoppedByQuit() async {
        let checked = agentWorktrees.values.flatMap(\.self).filter {
            $0.availability == .present && tabs(for: $0).isEmpty
        }
        let entries = checked.compactMap { entry(at: $0.path) }
        guard !entries.isEmpty else {
            copiesStoppedByQuit = []
            return
        }
        let found = await services.occupancy.busyReasons(of: entries, own: .stoppedByQuit)
        copiesStoppedByQuit = Set(
            found.filter { $0.value.contains(where: Self.isStoppedByQuit) }.map { PathKey.normalized($0.key) }
        )
    }

    private static func isStoppedByQuit(_ reason: BusyReason) -> Bool {
        switch reason {
        case .process, .leftBehind, .agentLock(_, alive: true): true
        case .agentLock(_, alive: false), .foreignLock, .drakkarTab, .setup, .unchecked: false
        }
    }

    /// True when quitting Drakkar would stop work in the agent's copy, by the last quit check and the
    /// subagents Drakkar's hooks follow; a copy with a Drakkar tab never, its agents are named instead.
    func isStoppedByQuit(_ copy: WorkspaceModel) -> Bool {
        guard tabs(for: copy).isEmpty else { return false }
        if copiesStoppedByQuit.contains(PathKey.normalized(copy.path)) { return true }
        guard let app else { return false }
        let activity = app.subagentActivity
        let runner = subagentMarker(of: copy).flatMap { activity.runner(in: $0, at: copy.path) }
        return (runner ?? activity.workflowRunner(at: copy.path)).map(app.isAlive) ?? false
    }

    /// Reads the uncommitted files, nested worktrees left out, the unique commits of a copy and, for an
    /// agent's copy, the commits its parent's branch lacks: Clean up keeps those even when another
    /// branch, such as a pushed one, holds them, unless the parent's branch has their changes.
    ///
    /// An agent's copy also gets its agent-file edits not carried into its parent. `nil` when git could
    /// not read it.
    ///
    /// The working tree is read every time: an edit changes neither a commit nor the index. The commit
    /// counts depend on commits alone, so they are kept by the copy's commit, its parent's and the
    /// refs (``hold(of:in:)``, ``uniqueCommits(of:in:refs:)``) and git is asked only once one moved.
    ///
    /// - Returns: The work, and the commits of the copy and of its parent's branch it was measured at:
    ///   `nil` outside an agent's copy or for one without a commit.
    private func readWork(of copy: WorkspaceModel, refs: CopyRefs) async -> (work: CopyWork, commits: CopyCommits?)? {
        let git = services.git
        var uncommitted: Int?
        var unique: Int?
        var ahead: Int?
        var changesInParent = false
        var agentFileEdits = AgentFileEdits.none
        var commits: CopyCommits?
        do {
            let inside = inventory.map { nested(in: $0, of: copy.path) } ?? []
            let status = try await git.status(in: copy.path).excluding(nested: inside)
            uncommitted = status.changes.count
            if let branch = copy.branch {
                unique = try await uniqueCommits(of: branch, in: copy.path, refs: refs)
            }
            if let parentPath = agentWorktrees.first(where: { $0.value.contains { $0 === copy } })?.key,
                let head = status.head
            {
                // By commit when the refs name the parent's: the answer is kept for the two commits.
                let base = countBase(of: parentPath)
                let parentTip = refs.commit(of: base) ?? base
                commits = CopyCommits(head: head, parentTip: parentTip)
                let hold = try await hold(of: head, in: parentTip)
                ahead = hold.missing
                changesInParent = hold.missing > 0 && hold.holdsAll
                agentFileEdits = await uncarriedAgentFiles(of: copy)
            }
        } catch {
            Self.log.error("Reading a copy's work failed", error: error)
            return nil
        }
        let work = CopyWork(
            uncommitted: uncommitted,
            uniqueCommits: unique,
            commitsAhead: ahead,
            changesInParent: changesInParent,
            agentFileEdits: agentFileEdits
        )
        return (work, commits)
    }

    // MARK: - Missing

    /// Forgets a copy whose folder is gone: closes its tabs and stops their agents, drops git's entry for
    /// it when that entry points to the missing folder, and removes its row.
    ///
    /// The sidebar asks first when one of its tabs is busy (``tabs(for:)``, ``TabModel/closingInterrupts``).
    /// Without an answer from the copy's machine nothing is forgotten.
    package func forgetMissing(_ copy: WorkspaceModel) async {
        guard copy.availability == .missing, !copy.isMain else { return }
        let key = PathKey.normalized(copy.path)
        if let gitdir = inventory?.gitdirs.first(where: { PathKey.normalized($0.key) == key })?.value {
            do {
                try await services.inventory.forgetEntry(gitdir: gitdir)
            } catch WorktreeEntryError.entryNotFound {
                // Already gone: git pruned it, or the user did.
            } catch {
                // The folder came back or the entry is not what it seems; the next refresh shows which.
                notice = .failure(title: "\(copy.name) not forgotten", detail: ErrorText.of(error))
                return
            }
        }
        for tab in tabs.filter({ $0.workspacePath == copy.path }) {
            close(tab, answer: .stop)
        }
        if workspaces.contains(where: { $0 === copy }) {
            noteWorkspaceDeleted(at: key, batch: nil, wasMerged: copy.isMerged)
            workspaces.removeAll { $0 === copy }
            forgetWorkspaceState(at: copy.path)
            rebuildWorkspaceTree()
            updatePreferences { $0.workspaceNames[key] = nil }
        }
        for (parent, agentCopies) in agentWorktrees where agentCopies.contains(where: { $0 === copy }) {
            agentWorktrees[parent] = agentCopies.filter { $0 !== copy }
            files?.languages.stopLanguageServers(in: copy.path)
        }
        if externalWorktrees.contains(where: { $0 === copy }) {
            externalWorktrees.removeAll { $0 === copy }
            files?.languages.stopLanguageServers(in: copy.path)
        }
        scheduleRefresh()
    }

    /// Forgets a missing copy, asking first with the close dialog when one of its tabs is busy.
    package func requestForget(_ copy: WorkspaceModel) {
        let busy = tabs.filter { $0.workspacePath == copy.path && $0.closingInterrupts }
        guard !busy.isEmpty, app?.settings.askBeforeClosingWorkingAgent ?? true else {
            Task { await forgetMissing(copy) }
            return
        }
        dialog = .close(CloseRequest(tabIDs: busy.map(\.id), forgetting: copy.path))
    }

    // MARK: - External actions

    /// Opens a shell tab in a copy's folder: Open terminal here on an agent's copy or external worktree.
    package func openShell(in copy: WorkspaceModel) {
        addTab(in: copy.path, kind: .shell, start: nil)
    }

    /// Removes git's lock from a worktree (Unlock…), then lists the copies again.
    ///
    /// The sidebar asks first, showing the lock's reason.
    package func unlock(_ copy: WorkspaceModel) async {
        guard copy.lock != nil, !copy.isMain else { return }
        do {
            try await services.git.unlockWorktree(at: copy.path, in: project.root)
        } catch {
            notice = .failure(title: "\(copy.name) not unlocked", detail: ErrorText.of(error))
            return
        }
        scheduleRefresh()
    }

    // MARK: - Watching

    /// Returns the filter that leaves out agents' copies and external worktrees but keeps git's records
    /// of worktrees.
    private func eventFilter(for inventory: Inventory) -> WorktreeEventFilter {
        let ignored = inventory.entries.filter { entry in
            switch entry.kind {
            case .agent, .external: true
            case .main, .workspace, .inRepositoryWorkspace: false
            }
        }
        let worktreeRecords = commonDir.map { $0.appending(path: "worktrees", directoryHint: .isDirectory) }
        return WorktreeEventFilter(
            ignoring: ignored.flatMap { WorktreeEventFilter.spellings(of: $0.worktree.path) },
            keeping: worktreeRecords.map(WorktreeEventFilter.spellings(of:)) ?? []
        )
    }

    /// Watches the folders outside the project that hold its worktrees: the workspaces folder under the
    /// workspace root and `<common dir>/worktrees` when the project is a linked worktree.
    ///
    /// Each folder is watched once it exists; the refresh after the first workspace is made starts it.
    func updateFolderWatches() async {
        guard isWatching else { return }
        folderWatchUpdates += 1
        let update = folderWatchUpdates
        let wanted = await watchedFolders()
        // Re-check after await: the watching may have stopped, or a later update read the folders anew.
        guard isWatching, update == folderWatchUpdates else { return }
        for (key, task) in folderWatchTasks where wanted[key] == nil {
            task.cancel()
            folderWatchTasks[key] = nil
        }
        for (key, folder) in wanted where folderWatchTasks[key] == nil {
            let changes = services.folderWatcher.changes(under: folder, latency: Self.watchLatency)
            folderWatchTasks[key] = Task { [weak self] in
                for await events in changes {
                    guard let self else { return }
                    // A project's worktree of a workspace of several repositories is its own store's to read.
                    guard let own = self.routeToGroupMembers(events) else { continue }
                    self.scheduleRefresh(for: own)
                }
            }
        }
    }

    /// The folders ``updateFolderWatches()`` watches, by normalized path; only those that exist.
    func watchedFolders() async -> [String: URL] {
        let rootKey = PathKey.normalized(project.root)
        var folders: [URL] = []
        if let layout = worktreeLayout, layout.root != nil {
            folders.append(layout.workspacesFolder(project: project.root))
        }
        if let commonDir {
            folders.append(commonDir.appending(path: "worktrees", directoryHint: .isDirectory))
        }
        var wanted: [String: URL] = [:]
        for folder in folders {
            let key = PathKey.normalized(folder)
            // The root's own stream already sees what is inside it.
            guard !PathKey.isWithin(key, rootKey) else { continue }
            switch await services.files.isFolder(folder) {
            case true?: wanted[key] = folder
            // One its machine could not tell of keeps the watch it has.
            case nil where folderWatchTasks[key] != nil: wanted[key] = folder
            default: break
            }
        }
        return wanted
    }

    // MARK: - Environment

    /// The variables a pane in `tab` gets on top of the inherited ones.
    ///
    /// In a workspace, its name, its `ws-N` number and its block of ports, which keep databases and
    /// servers of workspaces apart; in the folder of a workspace of several repositories, also its folder,
    /// its projects and where its block starts. In a workspace and the main checkout, also where the
    /// `worktree-create` hook puts its subagents' copies; in an agent's copy, only that, as its workspace has it.
    func workspaceEnvironment(of tab: TabModel) -> [String: String] {
        guard let owner = copyOwner(of: tab.workspacePath) else { return environment(at: tab.workspacePath) }
        return environment(at: owner).filter { $0.key == WorkspaceEnvironment.agentWorktrees }
    }

    /// The main checkout or workspace the agent's copy at `folder` is shown under; `nil` for a folder
    /// that is no agent's copy.
    func copyOwner(of folder: URL) -> URL? {
        let key = PathKey.normalized(folder)
        return agentWorktrees.first { $0.value.contains { PathKey.normalized($0.path) == key } }?.key
    }

    private func environment(at folder: URL) -> [String: String] {
        var own: [String: String] = [:]
        let agentsName: String?
        if folder == main.path {
            agentsName = WorktreeLocation.mainAgentsName
        } else if let workspace = workspaces.first(where: { $0.path == folder }) {
            guard workspace.isWorkspace else { return [:] }
            own = WorkspaceEnvironment.variables(for: workspace.path)
            own.merge(WorkspaceEnvironment.variables(ports: workspace.ports)) { _, port in port }
            if let group = workspaceGroup(of: workspace) {
                own[WorkspaceEnvironment.group] = WorkspaceEnvironment.path(of: group.folder)
                own.merge(WorkspaceEnvironment.variables(groupPorts: workspace.ports)) { _, port in port }
                own.merge(WorkspaceEnvironment.variables(projects: groupProjectNames(at: group.folder))) { _, names in
                    names
                }
            }
            agentsName = own[WorkspaceEnvironment.workspace]
        } else {
            return [:]
        }
        if let agentsName, let folder = agentWorktreesFolder(workspace: agentsName) {
            own[WorkspaceEnvironment.agentWorktrees] = WorkspaceEnvironment.path(of: folder)
        }
        return own
    }

    /// The folder the subagents' copies of the workspace `name` go to; `nil` while workspaces live
    /// inside the repository, where the hook leaves them in the agent's own place.
    func agentWorktreesFolder(workspace name: String) -> URL? {
        guard let layout = worktreeLayout, let root = layout.root else { return nil }
        return WorktreeLocation.agentsPath(root: root, key: layout.repoKey, workspace: name)
    }

    // MARK: - Ports

    /// Gives the workspaces made before ports a block each, in their markers, and shows it.
    ///
    /// Each workspace is asked once per run: one that gets no block, such as without a marker, is not
    /// asked again on every refresh.
    func assignMissingPorts() async {
        guard let layout = worktreeLayout else { return }
        let missing = workspaces.filter { workspace in
            workspace.isWorkspace && workspace.availability == .present && workspace.ports == nil
                && !portsAsked.contains(PathKey.normalized(workspace.path))
        }
        guard !missing.isEmpty else { return }
        portsAsked.formUnion(missing.map { PathKey.normalized($0.path) })
        let given = await services.worktrees.assignPorts(to: missing.map(\.path), in: project.root, layout: layout)
        // The list may have changed meanwhile: only workspaces still listed take their block.
        for (path, block) in given {
            workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(path) }?.update(ports: block)
        }
    }

    /// The folders the agent in `tab` reads beside its own, which it gets at every start: the
    /// projects a workspace of a folder of several left out, read in place.
    func additionalDirectories(of tab: TabModel) -> [URL] {
        guard let workspace = workspaces.first(where: { $0.path == tab.workspacePath }),
            let group = workspaceGroup(of: workspace)
        else { return [] }
        return projectsLeftOut(of: group)
    }

    /// The main checkouts of this folder's projects that `group` does not have: its agent reads them in
    /// place and edits none of them.
    func projectsLeftOut(of group: WorkspaceGroup) -> [URL] {
        repository.projects.filter { !$0.isRoot && group.member(of: $0.path) == nil }.map(\.path)
    }
}
