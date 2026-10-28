import DrakkarCore
import DrakkarServices
import Foundation

/// A carry of one copy's agent files that wrote something or left a conflict, for the window's notice.
package struct AgentFilesCarryNotice: Sendable, Hashable {
    /// The workspace or agent copy.
    package var copy: URL
    /// Its name, as its row shows it.
    package var copyName: String
    /// The name of the checkout its files went to or came from.
    package var baseName: String
    package var carry: AgentFilesCarry
    /// True when the user asked for it (``ProjectStore/carryAgentFiles(of:_:)``); false for one Drakkar
    /// made after a merge.
    package var byUser: Bool
    /// True for a workspace, false for an agent's copy, whose carries the window does not announce.
    package var isWorkspace = true
}

extension ProjectStore {
    // MARK: - Agent files

    /// Checks soon whether the copies that `refreshed` touches were merged into their bases or took
    /// their bases in, and carries their agent files when so: `refreshed` itself, its child workspaces
    /// and agents' copies, and for the main checkout every copy whose base it is.
    ///
    /// The check is git's (``AgentFilesSyncing``), so a merge counts whoever made it: Merge in Review,
    /// an agent, or git in a terminal. Agent-file edits travel with the branch, like code: a copy removed
    /// unmerged takes them with it.
    func scheduleAgentFileChecks(after refreshed: [WorkspaceModel]) {
        let candidates = refreshed.flatMap(agentFileCandidates(after:))
        guard !candidates.isEmpty else { return }
        pendingAgentFileChecks.formUnion(candidates.map { PathKey.normalized($0.path) })
        guard agentFileCheckTask == nil else { return }
        // Holds the store only while one workspace is checked; closing the project cancels it.
        agentFileCheckTask = Task { [weak self] in
            while !Task.isCancelled, let copy = self?.nextAgentFileCheck() {
                await self?.syncAgentFiles(of: copy)
            }
            if !Task.isCancelled { self?.agentFileCheckTask = nil }
        }
    }

    private func nextAgentFileCheck() -> WorkspaceModel? {
        while let key = pendingAgentFileChecks.popFirst() {
            // Re-check after await: an earlier check or a removal may have taken it.
            if let copy = copies.first(where: { PathKey.normalized($0.path) == key }) { return copy }
        }
        return nil
    }

    private func agentFileCandidates(after copy: WorkspaceModel) -> [WorkspaceModel] {
        if copy.isMain {
            return workspaces.filter { !mergeTarget(of: $0).isParent } + agentWorktrees(of: main)
        }
        let own = workspaces.contains { $0 === copy } || agentFilesBase(of: copy) != nil ? [copy] : []
        return own + children(of: copy) + agentWorktrees(of: copy)
    }

    /// Where the agent files of `copy` go back to: the folder and branch its Merge goes into for a
    /// workspace, its parent for an agent's copy; `nil` for the main checkout and external worktrees.
    package func agentFilesBase(of copy: WorkspaceModel) -> AgentFilesBase? {
        guard copy.availability == .present else { return nil }
        if workspaces.contains(where: { $0 === copy }) {
            let target = mergeTarget(of: copy)
            let gone = mergeParent(of: copy) == nil ? goneParent(of: copy) : nil
            return AgentFilesBase(folder: target.folder, ref: target.branch, replacing: gone)
        }
        guard let parent = agentWorktrees.first(where: { $0.value.contains { $0 === copy } })?.key else { return nil }
        return AgentFilesBase(folder: parent, ref: countBase(of: parent))
    }

    /// The folder of the parent workspace `copy` was made from once that parent is gone for good, so its
    /// files go where it merges now; `nil` for one made from the main checkout or whose parent may come
    /// back: a row kept while its folder is missing, or a Delete that still offers Undo.
    private func goneParent(of copy: WorkspaceModel) -> URL? {
        guard let parent = copy.markerParent else { return nil }
        let key = PathKey.normalized(parent)
        let listed = workspaces.contains { workspace in
            PathKey.normalized(workspace.path) == key
                && (copy.markerParentID == nil || workspace.markerID == copy.markerParentID)
        }
        guard !listed, app?.trash.offersUndo(of: parent) != true else { return nil }
        return parent
    }

    /// Checks `copy` now and carries its agent files when its branch was merged into its base or took
    /// its base in.
    ///
    /// A removal calls it first; the removal of a merged child keeps it on what it finds
    /// (``agentFilesKeep(_:)``).
    ///
    /// - Returns: The conflicts left open; empty when there are none, the copy is not synced or the
    ///   check failed.
    @discardableResult
    func syncAgentFiles(of copy: WorkspaceModel) async -> [AgentFileConflict] {
        guard let check = await checkAgentFiles(of: copy), check != .failed else { return [] }
        return copy.agentFileConflicts
    }

    /// Returns true when removing `copy` would lose agent-file edits once its merged ones are carried: a
    /// conflict the carry left, edits not carried or unread, or a check that failed or found its files
    /// belong to another base, which carries nothing.
    func agentFilesKeep(_ copy: WorkspaceModel) async -> Bool {
        switch await checkAgentFiles(of: copy) {
        case .failed?, .elsewhere?: return true
        default: break
        }
        guard copy.agentFileConflicts.isEmpty else { return true }
        return await uncarriedAgentFiles(of: copy).keepsCopy
    }

    /// Checks `copy` as ``syncAgentFiles(of:)`` does and returns what the check found; `nil` when the copy
    /// has no base or is gone.
    private func checkAgentFiles(of copy: WorkspaceModel) async -> AgentFilesCheck? {
        guard let base = agentFilesBase(of: copy) else { return nil }
        // Only the tip Drakkar saw merged, and only while the branch is still there: a stale mark must not
        // carry newer edits.
        let check = await services.agentFiles.check(copy.path, base: base, mergedTip: copy.mergedTip)
        // Re-check after await: the copy may have been removed meanwhile.
        guard copies.contains(where: { $0 === copy }) else { return nil }
        switch check {
        case .notSynced:
            copy.syncsAgentFiles = false
            copy.agentFilesElsewhere = false
            copy.agentFileConflicts = []
        case .unreadRecord:
            // Its base and conflicts are unknown: the ones last read stay.
            copy.syncsAgentFiles = true
        case .elsewhere(let conflicts):
            copy.syncsAgentFiles = true
            copy.agentFilesElsewhere = true
            copy.agentFileConflicts = conflicts
        case .unchanged(let conflicts):
            copy.syncsAgentFiles = true
            copy.agentFilesElsewhere = false
            copy.agentFileConflicts = conflicts
        case .carried(var carry):
            copy.syncsAgentFiles = true
            copy.agentFilesElsewhere = false
            if carry.direction == .fromBase { carry = await joinIntoCopy(carry, of: copy, base: base) }
            // Re-check after await: the copy may have been removed meanwhile.
            guard copies.contains(where: { $0 === copy }) else { return nil }
            show(carry, of: copy, base: base, byUser: false)
        case .failed:
            break
        }
        return check
    }

    /// Carries the agent files of `copy` now, merged or not: "Carry now" for a squash or rebase
    /// Drakkar cannot tell from git, or to bring the base's in.
    ///
    /// - Parameters:
    ///   - copy: The workspace or agent copy.
    ///   - direction: Into the base or from it.
    ///   - byUser: False for a carry Drakkar makes after a merge, whose notice shows only what it wrote.
    /// - Returns: What the carry did; `nil` when it did not run, with a notice that says why.
    @discardableResult
    package func carryAgentFiles(
        of copy: WorkspaceModel,
        _ direction: AgentFilesDirection,
        byUser: Bool = true
    ) async -> AgentFilesCarry? {
        await runAgentFiles(of: copy, byUser: byUser) { base throws(AgentFilesError) in
            try await services.agentFiles.carry(direction, copy: copy.path, base: base)
        }
    }

    /// Brings the base's edits of the agent files at `paths` into `copy`, the lines both changed between
    /// conflict markers, as Update project does for one file: once the copy's agent settles the markers,
    /// a carry takes its files as they are.
    ///
    /// - Returns: The conflicts still open; `nil` when the join did not run: the copy has no base to join
    ///   from, it is gone, or the join failed, with a notice that says why.
    func joinAgentFilesIntoCopy(_ paths: [String], of copy: WorkspaceModel) async -> [AgentFileConflict]? {
        guard !paths.isEmpty else { return copy.agentFileConflicts }
        guard let base = agentFilesBase(of: copy) else { return nil }
        do {
            let carry = try await services.agentFiles.joinIntoCopy(paths, copy: copy.path, base: base)
            let edits = await uncarriedAgentFiles(of: copy)
            // Re-check after await: the copy may have been removed meanwhile.
            guard copies.contains(where: { $0 === copy }) else { return nil }
            copy.agentFileConflicts = carry.conflicts
            copy.update(agentFileEdits: edits)
            return carry.conflicts
        } catch {
            notice = .failure(title: "Synced files of \(copy.name) not updated", detail: Self.explanation(of: error))
            return nil
        }
    }

    /// Of the agent files at `paths`, those Update project can join: text files on both sides.
    func joinableAgentFiles(_ paths: [String], of copy: WorkspaceModel) async -> [String] {
        var joinable: [String] = []
        for path in paths {
            guard let versions = await agentFileVersions(of: path, in: copy), let mine = versions.copy,
                let theirs = versions.base, (try? ReviewStore.text(of: mine)) != nil,
                (try? ReviewStore.text(of: theirs)) != nil
            else { continue }
            joinable.append(path)
        }
        return joinable
    }

    /// The agent files Drakkar wrote conflict markers into in `copy` that still hold a whole conflict
    /// with the join's labels, which a carry into the base leaves open.
    func agentFilesWithMarkers(of copy: WorkspaceModel) async -> [String] {
        guard let base = agentFilesBase(of: copy), let record = await services.agentFiles.record(of: copy.path)
        else { return [] }
        // The labels `AgentFilesSyncing.joinIntoCopy` writes, which the carry looks for too.
        let (ours, theirs) = (copy.path.lastPathComponent, base.folder.lastPathComponent)
        var marked: [String] = []
        for path in record.marked {
            guard let data = await agentFileVersions(of: path, in: copy)?.copy,
                ConflictMarkers.wholeConflict(in: data, ours: ours, theirs: theirs)
            else { continue }
            marked.append(path)
        }
        return marked
    }

    /// Settles one conflict in the agent files of `copy` as the user chose.
    package func resolveAgentFileConflict(
        _ conflict: AgentFileConflict,
        in copy: WorkspaceModel,
        choice: AgentFileChoice
    ) async {
        _ = await runAgentFiles(of: copy) { base throws(AgentFilesError) in
            try await services.agentFiles.resolve(conflict, choice: choice, copy: copy.path, base: base)
        }
    }

    /// Writes what the user chose for the agent files a merge of `copy` stops on, right before that merge:
    /// each into the copy, with the base's version as the agreed one, so the carry after it takes the copy's.
    ///
    /// - Returns: The paths whose copy or base changed since the choice, with nothing written; none when
    ///   every choice was written.
    /// - Throws: `AgentFilesError`; `.notSynced` when the copy has no base.
    func resolveAgentFilesForMerge(_ resolutions: [AgentFileResolution], of copy: WorkspaceModel)
        async throws(AgentFilesError) -> [String]
    {
        guard !resolutions.isEmpty else { return [] }
        guard let base = agentFilesBase(of: copy) else { throw .notSynced }
        let changed = try await services.agentFiles.resolveForMerge(resolutions, copy: copy.path, base: base)
        let written = Set(resolutions.map(\.path))
        // Re-check after await: the copy may have been removed meanwhile.
        if changed.isEmpty, copies.contains(where: { $0 === copy }) {
            copy.agentFileConflicts.removeAll { written.contains($0.path) }
        }
        return changed
    }

    /// The copy's and its base's agent-file changes since they last agreed, and the files a side could
    /// not read, for Review.
    package func agentFilesSummary(of copy: WorkspaceModel) async -> AgentFilesReading {
        await services.agentFiles.summary(of: copy.path)
    }

    /// The agent files `copy` changed since they last agreed with its base and did not carry there; none
    /// when its agent files are not synced, unreadable when they are but could not be read.
    ///
    /// Git holds none of them, so they keep an agent's copy from going clean until they are carried or
    /// the copy is deleted. Only the copy and its snapshot are read: the base has no say in what the
    /// copy would lose.
    func uncarriedAgentFiles(of copy: WorkspaceModel) async -> AgentFileEdits {
        await Self.uncarriedAgentFiles(at: copy.path, in: services.agentFiles)
    }

    /// The agent files the worktree at `folder` did not carry to its base, read without a model of it:
    /// for a project that is not open.
    ///
    /// - Parameters:
    ///   - folder: The worktree.
    ///   - agentFiles: The service that reads its agent files and snapshot.
    /// - Returns: The edits as ``uncarriedAgentFiles(of:)`` reads them.
    static func uncarriedAgentFiles(at folder: URL, in agentFiles: any AgentFilesSyncing) async -> AgentFileEdits {
        do {
            let paths = try await agentFiles.copyChanges(of: folder)?.map(\.path) ?? []
            return .files(paths.sorted(by: Self.shallowFirst))
        } catch {
            // Edits may be there unread: keeping the copy loses nothing, removing it might.
            return .unreadable
        }
    }

    /// `CLAUDE.md` before `.claude/skills/build/SKILL.md`: the files at the root first, then by path.
    private static func shallowFirst(_ first: String, _ second: String) -> Bool {
        let depths = (first.split(separator: "/").count, second.split(separator: "/").count)
        return depths.0 != depths.1 ? depths.0 < depths.1 : first < second
    }

    /// The snapshot's, the copy's and the base's version of one agent file of `copy`.
    package func agentFileVersions(of path: String, in copy: WorkspaceModel) async -> AgentFileVersions? {
        await services.agentFiles.versions(of: path, copy: copy.path)
    }

    /// Brings the base's edits of one conflicted agent file into `copy`, the lines both changed between
    /// conflict markers.
    ///
    /// The base's version becomes the agreed one, so a carry after the markers are settled takes the
    /// copy's file. Nothing is carried, so no carry notice follows.
    package func joinAgentFileIntoCopy(_ conflict: AgentFileConflict, in copy: WorkspaceModel) async {
        guard let base = agentFilesBase(of: copy) else { return }
        do {
            let carry = try await services.agentFiles.resolve(
                conflict,
                choice: .joinIntoCopy,
                copy: copy.path,
                base: base
            )
            // Re-check after await: the copy may have been removed meanwhile.
            guard copies.contains(where: { $0 === copy }) else { return }
            copy.agentFileConflicts = carry.conflicts
        } catch {
            notice = .failure(title: "\(conflict.path) not updated", detail: Self.explanation(of: error))
        }
    }

    /// The base's edits of the files a carry from the base left conflicted, brought into the copy with
    /// conflict markers where both changed the same lines, as git leaves code it merges: the copy's agent
    /// settles them there.
    private func joinIntoCopy(_ carry: AgentFilesCarry, of copy: WorkspaceModel, base: AgentFilesBase) async
        -> AgentFilesCarry
    {
        var result = carry
        for conflict in carry.conflicts where conflict.direction == .fromBase && conflict.reason == .bothChanged {
            guard
                let joined = try? await services.agentFiles.resolve(
                    conflict,
                    choice: .joinIntoCopy,
                    copy: copy.path,
                    base: base
                )
            else { continue }
            result.conflicts = joined.conflicts
        }
        return result
    }

    /// The name Review and the notices give the folder agent files of `copy` go back to: the main
    /// checkout's branch, a workspace's own name; `nil` when they go nowhere.
    package func agentFilesBaseName(of copy: WorkspaceModel) -> String? {
        agentFilesBase(of: copy).map { baseName(of: $0) }
    }

    private func baseName(of base: AgentFilesBase) -> String {
        guard let workspace = workspace(at: base.folder) else { return base.folder.lastPathComponent }
        return workspace.isMain ? mainName : workspace.name
    }

    /// The agent files a Merge of `copy` would leave conflicted: the files both it and its base changed
    /// in the same lines (or as a whole, or one deleted), and those an earlier carry left open.
    ///
    /// Merge checks them with the code, before anything is merged; empty for a copy without synced
    /// agent files.
    package func agentFileMergeConflicts(of copy: WorkspaceModel) async -> [ConflictFile] {
        // A child whose parent is gone takes its new target as its base first: the gone folder has no files.
        if agentFilesBase(of: copy)?.replacing != nil { await syncAgentFiles(of: copy) }
        guard case .read(let summary) = await agentFilesSummary(of: copy) else { return [] }
        let baseChanged = Set(summary.baseChanges.map(\.path))
        var files: [ConflictFile] = []
        for change in summary.copyChanges where baseChanged.contains(change.path) {
            guard let versions = await agentFileVersions(of: change.path, in: copy) else { continue }
            guard let count = Self.overlaps(versions) else { continue }
            files.append(ConflictFile(path: change.path, conflicts: count, isAgentFile: true))
        }
        let listed = Set(files.map(\.path))
        for conflict in summary.conflicts where conflict.direction == .toBase && !listed.contains(conflict.path) {
            files.append(ConflictFile(path: conflict.path, conflicts: nil, isAgentFile: true))
        }
        return files
    }

    /// The places both sides changed differently, `nil` when their changes join cleanly; a side that is
    /// not text, or gone, overlaps as a whole.
    static func overlaps(_ versions: AgentFileVersions) -> Int? {
        guard versions.copy != versions.base else { return nil }
        guard let copy = versions.copy, let base = versions.base,
            let mine = try? ReviewStore.text(of: copy), let theirs = try? ReviewStore.text(of: base),
            let agreed = try? versions.snapshot.map(ReviewStore.text(of:)) ?? ""
        else { return 1 }
        let merge = ThreeWayMerge(
            base: ReviewStore.lines(of: agreed),
            mine: ReviewStore.lines(of: mine),
            theirs: ReviewStore.lines(of: theirs)
        )
        let both = merge.differences.count(where: { $0.origin == .both })
        return both > 0 ? both : nil
    }

    /// Called by the window once it showed ``agentFilesCarry``.
    package func agentFilesCarryShown() {
        agentFilesCarry = nil
    }

    private func runAgentFiles(
        of copy: WorkspaceModel,
        byUser: Bool = true,
        _ body: (AgentFilesBase) async throws(AgentFilesError) -> AgentFilesCarry
    ) async -> AgentFilesCarry? {
        guard let base = agentFilesBase(of: copy) else { return nil }
        do {
            let carry = try await body(base)
            let edits = await uncarriedAgentFiles(of: copy)
            // Re-check after await: the copy may have been removed meanwhile.
            guard copies.contains(where: { $0 === copy }) else { return nil }
            show(carry, of: copy, base: base, byUser: byUser)
            copy.update(agentFileEdits: edits)
            // Its edits may have been all that kept a subagent's copy.
            scheduleSubagentCopyChecks(of: [copy])
            return carry
        } catch {
            notice = .failure(title: "Synced files of \(copy.name) not carried", detail: Self.explanation(of: error))
            return nil
        }
    }

    private func show(_ carry: AgentFilesCarry, of copy: WorkspaceModel, base: AgentFilesBase, byUser: Bool) {
        copy.agentFileConflicts = carry.conflicts
        guard byUser || !carry.isEmpty else { return }
        agentFilesCarry = AgentFilesCarryNotice(
            copy: copy.path,
            copyName: copy.name,
            baseName: baseName(of: base),
            carry: carry,
            byUser: byUser,
            isWorkspace: workspaces.contains { $0 === copy }
        )
    }

    static func explanation(of error: AgentFilesError) -> String {
        switch error {
        case .notSynced: "It has no synced files of its own: it was made before they were copied."
        case .elsewhere(let base): "They belong to \(base), which is not where it merges now."
        case .tooManyFiles: "There are too many synced files to compare."
        case .busy: "Another Drakkar is carrying synced files in this repository. Try again."
        case .noConflict: "The conflict was settled already."
        case .failed(let reason): reason
        }
    }
}
