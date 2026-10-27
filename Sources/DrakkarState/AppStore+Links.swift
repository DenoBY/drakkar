import DrakkarCore
import Foundation
import os

/// A workspace of a linked workspace in the project that lists it.
package struct LinkedWorkspacePlace {
    package let project: ProjectStore
    package let workspace: WorkspaceModel
}

extension AppStore {
    /// Returns the linked workspace `workspace` belongs to, `nil` when it is not linked.
    ///
    /// The link id the worktree's marker carries wins; a worktree without one is found by its path.
    package func link(of workspace: WorkspaceModel) -> WorkspaceLink? {
        if let id = workspace.linkID, let link = links.first(where: { $0.id == id }) {
            return link
        }
        return links.first { $0.member(at: workspace.path) != nil }
    }

    /// Returns the other repositories' worktrees of the linked workspace `workspace` belongs to.
    ///
    /// A member the last check found missing is left out: `claude` drops it on its next start.
    ///
    /// - Returns: The folders `claude` gets with `--add-dir`, in link order; empty when not linked.
    package func linkedDirectories(for workspace: WorkspaceModel) -> [URL] {
        guard let link = link(of: workspace) else { return [] }
        var missing = Set<String>()
        if case .unlinked(let gone) = state(of: link) {
            missing = Set(gone.map(PathKey.normalized))
        }
        return link.others(than: workspace.path).map(\.worktree).filter { !missing.contains(PathKey.normalized($0)) }
    }

    /// Returns whether every member of `link` is in place, as the last check found it.
    package func state(of link: WorkspaceLink) -> LinkState {
        linkStates[link.id] ?? .linked
    }

    /// Returns true when `workspace` is the member of its link that `claude` runs in.
    package func isLinkPrimary(_ workspace: WorkspaceModel) -> Bool {
        guard let link = link(of: workspace), let member = link.member(at: workspace.path) else { return false }
        return PathKey.normalized(member.projectRoot) == PathKey.normalized(link.primary)
    }

    /// Returns where the `claude` tab of the linked workspace `workspace` belongs to lives: the primary
    /// member's project and workspace, for the jump from another member's row.
    ///
    /// - Returns: `nil` when `workspace` is not linked, or the primary's project is not open or does not
    ///   list the worktree.
    package func primaryWorkspace(of workspace: WorkspaceModel) -> LinkedWorkspacePlace? {
        guard let link = link(of: workspace),
            let member = link.members.first(where: {
                PathKey.normalized($0.projectRoot) == PathKey.normalized(link.primary)
            }),
            let project = project(at: link.primary)
        else { return nil }
        let key = PathKey.normalized(member.worktree)
        guard let primary = project.copies.first(where: { PathKey.normalized($0.path) == key }) else { return nil }
        return LinkedWorkspacePlace(project: project, workspace: primary)
    }

    /// Unlinks a linked workspace: its record goes and its members stay as ordinary workspaces.
    ///
    /// Unlink in Delete and Dismiss on the unlinked note both end here. The members' markers lose the
    /// link id, so the next launch does not take them for a link either; `claude` keeps running and
    /// starts without `--add-dir` next time.
    package func unlink(_ id: UUID) async {
        guard let link = links.first(where: { $0.id == id }) else { return }
        forgetLink(id)
        for member in link.members {
            let key = PathKey.normalized(member.worktree)
            let model = project(at: member.projectRoot)?.copies.first { PathKey.normalized($0.path) == key }
            if model?.linkID == id { model?.linkID = nil }
        }
        for member in link.members where services.files.kind(of: member.worktree) == .folder {
            do {
                try await services.worktrees.setLinkID(nil, of: member.worktree)
            } catch {
                // The record is gone, so a marker keeping the id links nothing: no link has that id.
                Self.linkLog.error("Clearing a link id failed: \(String(describing: error), privacy: .private)")
            }
        }
    }

    /// Links the members of `link` again after ``unlink(_:)``: its record comes back and their markers
    /// take its id again.
    func relink(_ link: WorkspaceLink) async {
        if !links.contains(where: { $0.id == link.id }) { addLink(link) }
        for member in link.members {
            let key = PathKey.normalized(member.worktree)
            project(at: member.projectRoot)?.copies.first { PathKey.normalized($0.path) == key }?.linkID = link.id
            do {
                try await services.worktrees.setLinkID(link.id, of: member.worktree)
            } catch {
                Self.linkLog.error("Restoring a link id failed: \(String(describing: error), privacy: .private)")
            }
        }
    }

    /// Links the members of `link` again, as ``relink(_:)`` does, when every member's worktree is there:
    /// back from the trash or never gone, such as the one whose removal stopped.
    ///
    /// A link missing a member would only show as broken; its members stay ordinary workspaces then. A
    /// member erased instead of trashed, such as one on another volume, is as missing as one that
    /// failed to come back.
    func relinkIfWhole(_ link: WorkspaceLink) async {
        guard link.members.allSatisfy({ services.files.kind(of: $0.worktree) == .folder }) else { return }
        await relink(link)
    }

    /// Keeps a new linked workspace, for this and later launches.
    func addLink(_ link: WorkspaceLink) {
        links.append(link)
        linkStates[link.id] = .linked
        scheduleSave()
    }

    /// Drops the record of a link; its members' markers are left as they are.
    func forgetLink(_ id: UUID) {
        links.removeAll { $0.id == id }
        linkStates[id] = nil
        scheduleSave()
    }

    /// Checks the links with a member in the project at `root`: is every member's worktree still listed?
    ///
    /// Open projects answer from their last inventory; the others are asked with `git worktree list`.
    /// A project that cannot be listed because its folder is gone, such as one that moved, has lost its
    /// members; the members of one still in its folder keep their last answer, as a `git` that failed
    /// once tells nothing, while the other members follow their own lists.
    func verifyLinks(touching root: URL) async {
        let key = PathKey.normalized(root)
        let affected = Set(
            links.filter { link in link.members.contains { PathKey.normalized($0.projectRoot) == key } }.map(\.id)
        )
        guard !affected.isEmpty else { return }
        var roots: [String: URL] = [:]
        for link in links where affected.contains(link.id) {
            for member in link.members { roots[PathKey.normalized(member.projectRoot)] = member.projectRoot }
        }
        var lists: [URL: [Worktree]] = [:]
        var unanswered = Set<String>()
        for projectRoot in roots.values {
            if let inventory = project(at: projectRoot)?.inventory {
                lists[projectRoot] = inventory.entries.map(\.worktree)
                continue
            }
            do {
                lists[projectRoot] = try await services.git.worktrees(in: projectRoot)
            } catch {
                Self.linkLog.error("Listing a linked project failed: \(String(describing: error), privacy: .private)")
                if services.files.kind(of: projectRoot) == .folder {
                    unanswered.insert(PathKey.normalized(projectRoot))
                }
            }
        }
        // Re-check after await: links may have been added or removed meanwhile.
        for link in links where affected.contains(link.id) {
            let fresh = link.state(worktrees: Self.listsByMemberRoot(lists, of: link))
            let state = Self.keepingUnanswered(fresh, previous: linkStates[link.id], of: link, unanswered: unanswered)
            if linkStates[link.id] != state { linkStates[link.id] = state }
        }
    }

    /// `fresh`, with the members of the `unanswered` projects missing only when `previous` had them so:
    /// `fresh` counts a project without a list as having lost its members.
    private static func keepingUnanswered(
        _ fresh: LinkState,
        previous: LinkState?,
        of link: WorkspaceLink,
        unanswered: Set<String>
    ) -> LinkState {
        guard !unanswered.isEmpty else { return fresh }
        func missingKeys(_ state: LinkState?) -> Set<String> {
            guard case .unlinked(let missing) = state else { return [] }
            return Set(missing.map { PathKey.normalized($0) })
        }
        let nowMissing = missingKeys(fresh)
        let wasMissing = missingKeys(previous)
        let missing = link.members.filter { member in
            let key = PathKey.normalized(member.worktree)
            return unanswered.contains(PathKey.normalized(member.projectRoot))
                ? wasMissing.contains(key) : nowMissing.contains(key)
        }
        return missing.isEmpty ? .linked : .unlinked(missing: missing.map(\.worktree))
    }

    /// The lists keyed by the project roots as `link` spells them, so the link finds them.
    private static func listsByMemberRoot(_ lists: [URL: [Worktree]], of link: WorkspaceLink) -> [URL: [Worktree]] {
        let byKey = Dictionary(
            lists.map { (PathKey.normalized($0.key), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        var result: [URL: [Worktree]] = [:]
        for member in link.members {
            result[member.projectRoot] = byKey[PathKey.normalized(member.projectRoot)]
        }
        return result
    }

    /// Keeps the id of a Claude session that started in a linked workspace with its link.
    func recordLinkedSession(_ sessionID: String, in workspace: WorkspaceModel) {
        guard let link = link(of: workspace), let index = links.firstIndex(where: { $0.id == link.id }),
            !links[index].sessions.contains(sessionID)
        else { return }
        links[index].sessions.append(sessionID)
        scheduleSave()
    }

    /// Takes the new name of a linked member's branch: the link's branch follows once every member is
    /// on it, since the link names the one branch they share.
    func noteBranchRenamed(in workspace: WorkspaceModel, to branch: String) {
        guard let link = link(of: workspace), link.branch != branch,
            let index = links.firstIndex(where: { $0.id == link.id })
        else { return }
        let allOnBranch = link.members.allSatisfy { member in
            let key = PathKey.normalized(member.worktree)
            let model = project(at: member.projectRoot)?.workspaces.first { PathKey.normalized($0.path) == key }
            return model?.branch == branch
        }
        guard allOnBranch else { return }
        links[index].branch = branch
        scheduleSave()
    }

    private static let linkLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// Returns the context a session or subagent starting in the pane `agentID` gets.
    ///
    /// A session (`SessionStart`) gets the Always rules of its project's flow and, in a workspace of a folder
    /// of several, its projects; in a linked workspace both a session and a subagent (`SubagentStart`) get
    /// the other repositories of the task. The rules
    /// stay out of subagents: a role has its own instructions. A session resumed, cleared or compacted
    /// also gets the reports of the workspaces its agent created that it has not had yet
    /// (``missedReports(for:session:source:)``).
    ///
    /// - Parameters:
    ///   - agentID: The pane.
    ///   - event: `.sessionStart` or `.subagentStart`.
    ///   - session: The session that starts, from the event.
    ///   - source: Why the session starts, from the event.
    /// - Returns: `nil` when there is nothing to add.
    func sessionStartContext(
        forAgent agentID: String,
        event: HookEvent.Name,
        session: String? = nil,
        source: String? = nil
    ) async -> String? {
        guard let place = place(ofAgent: agentID) else { return nil }
        let rules = event == .sessionStart ? flows.rulesContext(forProject: place.project.project.root) : nil
        var reports: String?
        if event == .sessionStart, let session {
            reports = missedReports(for: place.pane, session: session, source: source)
        }
        let linked = await linkedSessionContext(place)
        let group = event == .sessionStart ? groupSessionContext(place) : nil
        let parts = [linked, group, rules, reports].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// The projects of the workspace of a folder of several `place` runs in; `nil` for any other workspace.
    private func groupSessionContext(_ place: AgentPlace) -> String? {
        let project = place.project
        guard let group = project.workspaceGroup(of: project.workspace(of: place.tab)) else { return nil }
        return group.sessionContext(leftOut: project.projectsLeftOut(of: group))
    }

    /// The other repositories of the linked workspace of `place`; `nil` when it is not linked.
    private func linkedSessionContext(_ place: AgentPlace) async -> String? {
        let workspace = place.project.workspace(of: place.tab)
        guard let link = link(of: workspace) else { return nil }
        let others = link.others(than: workspace.path).map(\.worktree)
        guard !others.isEmpty else { return nil }
        let counts = await changedFileCounts(in: others)
        // Re-check after await: the link may have been removed meanwhile.
        guard let current = links.first(where: { $0.id == link.id }) else { return nil }
        return current.sessionContext(at: workspace.path, changedFiles: counts)
    }

    /// Uncommitted files in each folder; a folder whose `git status` is not done in time has no count,
    /// as the `SessionStart` hook waits for the reply.
    private func changedFileCounts(in folders: [URL]) async -> [URL: Int] {
        let git = services.git
        let reads = folders.map { folder in
            Task { try? await git.status(in: folder).changes.count }
        }
        let deadline = Task {
            try? await Task.sleep(for: Self.changedFilesTimeout)
            for read in reads { read.cancel() }
        }
        defer { deadline.cancel() }
        var counts: [URL: Int] = [:]
        for (folder, read) in zip(folders, reads) {
            counts[folder] = await read.value
        }
        return counts
    }

    /// How long the count of changed files may take; the hook's `curl` gives up after 2 s.
    static let changedFilesTimeout = Duration.seconds(1)
}
