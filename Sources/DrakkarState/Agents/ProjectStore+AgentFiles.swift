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
}

/// Agent-file edits Drakkar saved from a copy it removed before they were carried, for the window's notice.
package struct AgentFilesKeptNotice: Sendable, Hashable {
    /// The removed copy's name, as its row showed it.
    package var copyName: String
    package var kept: AgentFilesKept
}

extension ProjectStore {
    // MARK: - Agent files

    /// Checks soon whether the copies that `refreshed` touches were merged into their bases or took
    /// their bases in, and carries their agent files when so: `refreshed` itself, its child workspaces
    /// and agents' copies, and for the main checkout every copy whose base it is.
    ///
    /// The check is git's (``AgentFilesSyncing``), so a merge counts whoever made it: Merge in Review,
    /// an agent, or git in a terminal.
    func scheduleAgentFileChecks(after refreshed: [WorkspaceModel]) {
        let candidates = refreshed.flatMap(agentFileCandidates(after:))
        guard !candidates.isEmpty else { return }
        pendingAgentFileChecks.formUnion(candidates.map { PathKey.normalized($0.path) })
        guard agentFileCheckTask == nil else { return }
        // Holds the store only while one copy is checked; closing the project cancels it.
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
            return AgentFilesBase(folder: target.folder, ref: target.branch)
        }
        guard let parent = agentWorktrees.first(where: { $0.value.contains { $0 === copy } })?.key else { return nil }
        return AgentFilesBase(folder: parent, ref: countBase(of: parent))
    }

    /// Checks `copy` now and carries its agent files when its branch was merged into its base or took
    /// its base in.
    ///
    /// - Returns: The conflicts left open; empty when there are none, the copy is not synced or the
    ///   check failed.
    @discardableResult
    func syncAgentFiles(of copy: WorkspaceModel) async -> [AgentFileConflict] {
        guard let base = agentFilesBase(of: copy) else { return [] }
        // Only the tip Drakkar saw merged, and only while the branch is still there: a stale mark must not
        // carry newer edits.
        let check = await services.agentFiles.check(copy.path, base: base, mergedTip: copy.mergedTip)
        // Re-check after await: the copy may have been removed meanwhile.
        guard copies.contains(where: { $0 === copy }) else { return [] }
        switch check {
        case .notSynced:
            copy.syncsAgentFiles = false
            copy.agentFileConflicts = []
        case .elsewhere(let conflicts), .unchanged(let conflicts):
            copy.syncsAgentFiles = true
            copy.agentFileConflicts = conflicts
        case .carried(let carry):
            copy.syncsAgentFiles = true
            show(carry, of: copy, base: base, byUser: false)
        case .failed:
            return []
        }
        return copy.agentFileConflicts
    }

    /// Carries what a merge of `copy` brought, then saves what is left of its agent-file edits outside the
    /// project: every removal calls it, and it never stops one.
    ///
    /// Edits not carried (unmerged, conflicted, squashed in a terminal, a subagent's that never
    /// committed) go to `~/.drakkar/agent-files-kept/<project>/<copy>-<time>/`; ``agentFilesKept`` says so.
    func saveAgentFilesBeforeRemoval(of copy: WorkspaceModel) async {
        await syncAgentFiles(of: copy)
        guard let kept = await services.agentFiles.keep(copy.path, repository: project.name) else { return }
        agentFilesKept = AgentFilesKeptNotice(copyName: copy.name, kept: kept)
    }

    /// Called by the window once it showed ``agentFilesKept``.
    package func agentFilesKeptShown() {
        agentFilesKept = nil
    }

    /// Carries the agent files of `copy` now, merged or not: "Carry now" for a squash or rebase
    /// Drakkar cannot tell from git, or to bring the base's in.
    package func carryAgentFiles(of copy: WorkspaceModel, _ direction: AgentFilesDirection) async {
        await runAgentFiles(of: copy) { base throws(AgentFilesError) in
            try await services.agentFiles.carry(direction, copy: copy.path, base: base)
        }
    }

    /// Settles one conflict in the agent files of `copy` as the user chose.
    package func resolveAgentFileConflict(
        _ conflict: AgentFileConflict,
        in copy: WorkspaceModel,
        choice: AgentFileChoice
    ) async {
        await runAgentFiles(of: copy) { base throws(AgentFilesError) in
            try await services.agentFiles.resolve(conflict, choice: choice, copy: copy.path, base: base)
        }
    }

    /// The copy's and its base's agent-file changes since they last agreed, for Review; `nil` when the
    /// copy's agent files are not synced.
    package func agentFilesSummary(of copy: WorkspaceModel) async -> AgentFilesSummary? {
        await services.agentFiles.summary(of: copy.path)
    }

    /// The snapshot's, the copy's and the base's version of one agent file of `copy`.
    package func agentFileVersions(of path: String, in copy: WorkspaceModel) async -> AgentFileVersions? {
        await services.agentFiles.versions(of: path, copy: copy.path)
    }

    /// Called by the window once it showed ``agentFilesCarry``.
    package func agentFilesCarryShown() {
        agentFilesCarry = nil
    }

    private func runAgentFiles(
        of copy: WorkspaceModel,
        _ body: (AgentFilesBase) async throws(AgentFilesError) -> AgentFilesCarry
    ) async {
        guard let base = agentFilesBase(of: copy) else { return }
        do {
            let carry = try await body(base)
            // Re-check after await: the copy may have been removed meanwhile.
            guard copies.contains(where: { $0 === copy }) else { return }
            show(carry, of: copy, base: base, byUser: true)
        } catch {
            notice = .failure(title: "Agent files of \(copy.name) not carried", detail: Self.explanation(of: error))
        }
    }

    private func show(_ carry: AgentFilesCarry, of copy: WorkspaceModel, base: AgentFilesBase, byUser: Bool) {
        copy.agentFileConflicts = carry.conflicts
        guard byUser || !carry.isEmpty else { return }
        let baseName = workspace(at: base.folder)?.name ?? base.folder.lastPathComponent
        agentFilesCarry = AgentFilesCarryNotice(
            copy: copy.path,
            copyName: copy.name,
            baseName: baseName,
            carry: carry,
            byUser: byUser
        )
    }

    private static func explanation(of error: AgentFilesError) -> String {
        switch error {
        case .notSynced: "It has no agent files of its own: it was made before they were copied."
        case .elsewhere(let base): "They belong to \(base), which is not where it merges now."
        case .tooManyFiles: "There are too many agent files to compare."
        case .busy: "Another Drakkar is carrying agent files in this repository. Try again."
        case .noConflict: "The conflict was settled already."
        case .failed(let reason): reason
        }
    }
}
