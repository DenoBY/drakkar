#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Reads what a Delete removes from a fresh worktree list of the repository, by the same code wherever it runs: the
/// window reads its machine through a host, a host's engine reads its own disk.
///
/// What only a window knows — its tabs, the setups it started, the tokens of its agents — comes with the reader;
/// a reader without them counts none.
package struct RemovalReader: Sendable {
    /// Root of the main checkout.
    package var root: URL
    package var inventory: any WorktreeInventory
    package var occupancy: any WorktreeOccupancy
    package var leftBehind: any LeftBehindProcesses
    package var git: any GitClient
    /// Returns which of the paths in a worktree are links Drakkar made to the files of a folder of several
    /// repositories: `(paths, worktree, root)`.
    package var rootLinks: @Sendable ([String], URL, URL) async -> Set<String>
    /// Returns the project's teardown command, `nil` when there is none.
    ///
    /// It throws when the machine cannot tell: a removal that runs no teardown the project has must not go on.
    package var teardown: @Sendable () async throws -> String?
    /// The branch work is measured against: commits not in it are lost with a deleted branch.
    package var base: String
    /// Normalized paths of the worktrees that have tabs.
    package var tabPaths: Set<String> = []
    /// The first line of each setup or full setup running in the workspaces, by normalized path.
    package var runningSetups: [String: String] = [:]
    /// Normalized paths of the workspaces whose full setup runs.
    package var runningFullSetups: Set<String> = []
    /// The tokens this Drakkar's agents carry: a process outside its tabs that carries one was left behind by one
    /// of them.
    package var agentTokens: Set<String> = []

    package init(
        root: URL,
        inventory: any WorktreeInventory,
        occupancy: any WorktreeOccupancy,
        leftBehind: any LeftBehindProcesses,
        git: any GitClient,
        rootLinks: @escaping @Sendable ([String], URL, URL) async -> Set<String>,
        teardown: @escaping @Sendable () async throws -> String?,
        base: String
    ) {
        self.root = root
        self.inventory = inventory
        self.occupancy = occupancy
        self.leftBehind = leftBehind
        self.git = git
        self.rootLinks = rootLinks
        self.teardown = teardown
        self.base = base
    }

    /// Reads the worktrees a removal of the worktree at `path` takes, the repository laid out as `layout`.
    ///
    /// - Parameters:
    ///   - path: The worktree the user or the agent deletes.
    ///   - layout: Where the project's workspaces live.
    ///   - mergedTip: A tip of the target's branch known to be in the branch it was merged into, such as the one a
    ///     squash took; at that tip the branch loses nothing.
    /// - Returns: The target and every worktree removed with it, with what removing each costs.
    /// - Throws: ``RemovalReadError`` when git does not list the worktree, the plan cannot name what goes with it or
    ///   the machine cannot tell what runs there; git's error.
    package func snapshot(of path: URL, layout: WorktreeLayout, mergedTip: String?) async throws -> RemovalSnapshot {
        let inventory = try await inventory.inventory(
            of: root,
            inRepositoryFolder: layout.inRepositoryFolder,
            drakkarRoot: layout.root
        )
        let key = PathKey.normalized(path)
        guard let target = inventory.entries.first(where: { PathKey.normalized($0.worktree.path) == key }) else {
            throw RemovalReadError.notListed
        }
        let paths: [URL]
        do {
            paths = try RemovalSnapshot.members(of: target.worktree.path, in: inventory.entries)
        } catch {
            throw RemovalReadError.plan(error)
        }
        let entries = paths.compactMap { path in inventory.entries.first { $0.worktree.path == path } }
        let busy = await markingLeftBehind(await occupancy.busyReasons(of: entries))
        guard !busy.values.joined().contains(.unchecked) else { throw RemovalReadError.unchecked }
        var members: [RemovedWorktree] = []
        for entry in entries {
            let isTarget = entry.worktree.path == target.worktree.path
            // The processes of Drakkar's own tabs are not in `busy`; every process left is someone else's.
            var reasons = busy[entry.worktree.path] ?? []
            // Delete closes the target's own tabs first; a tab in a copy inside it is another agent's work.
            if !isTarget, tabPaths.contains(PathKey.normalized(entry.worktree.path)) {
                reasons.append(.drakkarTab)
            }
            let entryKey = PathKey.normalized(entry.worktree.path)
            if let command = runningSetups[entryKey] {
                reasons.append(.setup(command: command, isFull: runningFullSetups.contains(entryKey)))
            }
            members.append(
                try await removedWorktree(
                    entry,
                    busy: reasons,
                    inventory: inventory,
                    mergedTip: isTarget ? mergedTip : nil
                )
            )
        }
        let isWorkspace = target.kind == .workspace || target.kind == .inRepositoryWorkspace
        var snapshot = RemovalSnapshot(
            worktrees: inventory.entries,
            target: target.worktree.path,
            members: members,
            teardown: isWorkspace ? try await teardown() : nil
        )
        if let branch = snapshot.targetMember?.branch {
            let copyBranches = members.compactMap { member -> String? in
                guard case .agent = member.kind else { return nil }
                return member.branch
            }
            snapshot.lostWithBranch = try await git.uniqueCommits(branches: [branch] + copyBranches, in: root)
        }
        return snapshot
    }

    /// `busy` with each process outside Drakkar's tabs that carries one of ``agentTokens`` marked left behind: an
    /// agent's background command whose shell ended, which Delete stops without asking.
    private func markingLeftBehind(_ busy: [URL: [BusyReason]]) async -> [URL: [BusyReason]] {
        let pids = Set(
            busy.values.joined().compactMap { reason -> Int32? in
                guard case .process(let pid, _) = reason else { return nil }
                return pid
            }
        )
        guard !pids.isEmpty, !agentTokens.isEmpty else { return busy }
        let marked = await leftBehind.marked(among: pids, carrying: DrakkarEnvironment.token, oneOf: agentTokens)
        return busy.mapValues { reasons in
            reasons.map { reason in
                guard case .process(let pid, let name) = reason, marked.contains(pid) else { return reason }
                return .leftBehind(pid: pid, name: name)
            }
        }
    }

    /// Reads the work and the branch of one worktree of a removal.
    private func removedWorktree(
        _ entry: ClassifiedWorktree,
        busy: [BusyReason],
        inventory: Inventory,
        mergedTip: String?
    ) async throws -> RemovedWorktree {
        let path = entry.worktree.path
        let key = PathKey.normalized(path)
        var uncommitted: [String] = []
        var head = entry.worktree.head
        if !entry.worktree.isPrunable {
            let nested = inventory.nestedByCopy.first { PathKey.normalized($0.key) == key }?.value ?? []
            let status = try await git.status(in: path).excluding(nested: nested)
            // Links Drakkar made to the files of a folder of several repositories are no one's work.
            let changed = status.changes.map(\.path)
            let links = await rootLinks(changed, path, root)
            uncommitted = changed.filter { !links.contains($0) }
            head = status.head ?? head
        }
        let branch = entry.worktree.isDetached ? nil : entry.worktree.branch
        var unique = 0
        var merged = false
        if let branch {
            unique = try await git.uniqueCommits(branches: [branch], in: root)
            merged = try await git.commitCount("\(base)..\(branch)", in: root) == 0
        } else if let head {
            // A detached HEAD has no branch to keep its commits; those outside main go with the folder.
            unique = try await git.commitCount("\(base)..\(head)", in: root)
        }
        if let mergedTip, head == mergedTip {
            unique = 0
            merged = true
        }
        return RemovedWorktree(
            path: path,
            kind: entry.kind,
            branch: branch,
            lock: entry.lock,
            isMissing: entry.worktree.isPrunable,
            busy: busy,
            uncommitted: uncommitted,
            uniqueCommits: unique,
            mergedIntoBase: merged,
            head: head
        )
    }
}
