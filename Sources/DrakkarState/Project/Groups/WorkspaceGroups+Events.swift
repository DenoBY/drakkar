import DrakkarModel
import DrakkarServices
import Foundation

/// The events of a folder of several repositories: the folder's own stream sees them all, and each one inside a
/// repository or a project's worktree of a workspace goes to the store that reads it.
extension WorkspaceGroups {
    /// Hands each event inside a member's folder to that member and returns the others; a change on the
    /// first level checks again which repositories the folder holds.
    ///
    /// - Returns: The events of the folder itself; `nil` when every one went to a member. An empty batch,
    ///   which stands for dropped events, reaches every member and comes back.
    func routeToMembers(_ events: [FileEvent]) -> [FileEvent]? {
        if mayChangeProjects(events) { watch.scheduleProjectsCheck() }
        guard !members.isEmpty else { return events }
        guard !events.isEmpty else {
            for member in members { member.takeEvents([]) }
            return events
        }
        let folders = members.map { (member: $0, spellings: WorktreeEventFilter.spellings(of: $0.model.project.root)) }
        var own: [FileEvent] = []
        var routed: [(member: any ProjectMember, events: [FileEvent])] = []
        for event in events {
            if let folder = folders.first(where: { $0.spellings.contains { PathKey.isWithin(event.path, $0) } }) {
                if let index = routed.firstIndex(where: { $0.member === folder.member }) {
                    routed[index].events.append(event)
                } else {
                    routed.append((folder.member, [event]))
                }
                continue
            }
            own.append(event)
            // Dropped events above a member's folder: it reads everything again too.
            guard event.flags.contains(.mustRescan) else { continue }
            for folder in folders where folder.spellings.contains(where: { PathKey.isWithin($0, event.path) }) {
                folder.member.takeEvents([])
            }
        }
        for (member, events) in routed {
            member.takeEvents(events)
        }
        return own.isEmpty ? nil : own
    }

    /// Hands each event inside a project's worktree of a workspace of this folder of several repositories to
    /// the store that reads that project, and returns the others.
    ///
    /// The worktrees lie in the folder's workspaces folder, `<location>/<root key>/<name>/<project>`: only
    /// the folder's stream sees them, and the folder's refresh reads none of them.
    ///
    /// - Returns: The events of no project's worktree; `nil` when every one went to a project. An empty batch,
    ///   which stands for dropped events, reaches every project with a worktree there and comes back.
    func routeToGroupMembers(_ events: [FileEvent]) -> [FileEvent]? {
        guard owner == nil, !members.isEmpty else { return events }
        let worktrees = groupWorktrees()
        guard !worktrees.isEmpty else { return events }
        var own: [FileEvent] = []
        var routed: [(store: any ProjectMember, events: [FileEvent])] = []
        func route(_ events: [FileEvent], to store: any ProjectMember) {
            if let index = routed.firstIndex(where: { $0.store === store }) {
                routed[index].events += events
            } else {
                routed.append((store, events))
            }
        }
        if events.isEmpty {
            for worktree in worktrees { route([], to: worktree.store) }
        }
        for event in events {
            if let worktree = worktrees.first(where: { $0.spellings.contains { PathKey.isWithin(event.path, $0) } }) {
                route([event], to: worktree.store)
                continue
            }
            own.append(event)
            // Dropped events above a worktree: its project reads everything again too.
            guard event.flags.contains(.mustRescan) else { continue }
            for worktree in worktrees where worktree.spellings.contains(where: { PathKey.isWithin($0, event.path) }) {
                route([event], to: worktree.store)
            }
        }
        for (store, events) in routed { store.watch.scheduleRefresh(for: events) }
        return events.isEmpty || !own.isEmpty ? own : nil
    }

    /// Every project's worktree of the workspaces of this folder that a member reads, with that member and
    /// the spellings of its path.
    private func groupWorktrees() -> [(store: any ProjectMember, spellings: [String])] {
        workspaceGroups.flatMap { group in
            group.members.compactMap { member in
                let key = PathKey.normalized(member.project)
                guard let store = members.first(where: { PathKey.normalized($0.model.project.root) == key }) else {
                    return nil
                }
                return (store, WorktreeEventFilter.spellings(of: member.worktree))
            }
        }
    }

    /// Whether `events` may add or remove a repository: the folder's own `.git`, a folder on the first level, its
    /// `.git` or `.gitmodules` changed, or events were dropped.
    ///
    /// While the folder is no repository itself, anything inside its `.git` counts too: `git init` or a clone may
    /// still be writing it when the first check reads it.
    private func mayChangeProjects(_ events: [FileEvent]) -> Bool {
        guard owner == nil else { return false }
        if events.isEmpty || events.contains(where: { $0.flags.contains(.mustRescan) }) { return true }
        let roots = WorktreeEventFilter.spellings(of: model.project.root)
        let isRepository = model.repository.isGit
        return events.contains { event in
            guard let relative = roots.lazy.compactMap({ PathKey.relative(event.path, to: $0) }).first else {
                return false
            }
            let parts = relative.split(separator: "/")
            guard let first = parts.first else { return false }
            if first == ".git" { return parts.count == 1 || !isRepository }
            switch parts.count {
            case 1: return event.flags.contains(.isDirectory) || first == ".gitmodules"
            case 2: return parts[1] == ".git"
            default: return false
            }
        }
    }
}
