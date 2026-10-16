import DrakkarCore
import Foundation

/// A row under a workspace in the sidebar: one of its child workspaces.
package struct ChildRow {
    /// The project that lists the child; another project for one that exists only in the other
    /// repository of a linked parent.
    package let project: ProjectStore
    package let workspace: WorkspaceModel
    /// True when the child lives only in another project: its row is dimmed and opens that project.
    package let isElsewhere: Bool
}

/// A row click for the sidebar of another project: a child row that lives there, or a linked
/// workspace's primary half.
package struct HandedRowClick: Hashable, Sendable {
    /// ``ProjectStore/id`` of the project whose sidebar takes it.
    package let project: URL
    /// The folder of the clicked row's workspace.
    package let workspace: URL
}

extension AppStore {
    /// Shows `project` in Workspaces and hands its sidebar a click on the row of `workspace`.
    ///
    /// That sidebar clicks the row as the user would, so a row without tabs gets its menu there
    /// instead of an agent started (`Main.dc.html`, "row menu without tabs").
    package func handRowClick(_ workspace: WorkspaceModel, to project: ProjectStore) {
        select(project)
        project.show(.workspaces)
        handedRowClick = HandedRowClick(project: project.id, workspace: workspace.path)
    }

    /// The workspace whose row click was handed to `project`; the click is cleared as it is taken.
    ///
    /// - Returns: `nil` when no click waits for `project` or its workspace is gone.
    package func takeRowClick(in project: ProjectStore) -> WorkspaceModel? {
        guard let click = handedRowClick, click.project == project.id else { return nil }
        handedRowClick = nil
        return project.listedWorkspace(at: click.workspace)
    }

    /// The rows under `workspace` in the sidebar of `project`.
    ///
    /// For a workspace that is not linked they are its children. A linked parent shows the children of
    /// all its halves (`Main.dc.html`, "Proposal — agent workspaces", block 3): a pair once, as the
    /// half in this project; a child that exists only in another repository as a row of that project.
    /// The order is the primary half's children first, then those only the other halves have.
    ///
    /// - Parameters:
    ///   - workspace: A workspace of `project`.
    ///   - project: The project whose sidebar asks.
    /// - Returns: The rows in sidebar order; empty for a workspace without children.
    package func childRows(of workspace: WorkspaceModel, in project: ProjectStore) -> [ChildRow] {
        let own = project.children(of: workspace)
        guard let link = link(of: workspace) else {
            return own.map { ChildRow(project: project, workspace: $0, isElsewhere: false) }
        }
        let ownRoot = PathKey.normalized(project.project.root)
        let primaryRoot = PathKey.normalized(link.primary)
        let isPrimary = { (member: WorkspaceLink.Member) in PathKey.normalized(member.projectRoot) == primaryRoot }
        let members = link.members.filter(isPrimary) + link.members.filter { !isPrimary($0) }
        var rows: [ChildRow] = []
        var seen = Set<String>()
        func add(_ store: ProjectStore, _ child: WorkspaceModel) {
            guard seen.insert(PathKey.normalized(child.path)).inserted else { return }
            rows.append(ChildRow(project: store, workspace: child, isElsewhere: store !== project))
        }
        for member in members {
            if PathKey.normalized(member.projectRoot) == ownRoot {
                own.forEach { add(project, $0) }
                continue
            }
            guard let store = self.project(at: member.projectRoot),
                let parentHalf = store.listedWorkspace(at: member.worktree)
            else { continue }
            for child in store.children(of: parentHalf) {
                if let local = half(of: child, in: project) {
                    // A pair: its half here stands for it, under this parent or wherever it is listed.
                    if own.contains(where: { $0 === local }) { add(project, local) }
                } else {
                    add(store, child)
                }
            }
        }
        own.forEach { add(project, $0) }
        return rows
    }

    /// The other half of a linked workspace, for the `⇄` chip: the first other member, in the project
    /// that lists it.
    ///
    /// - Returns: `nil` when `workspace` is not linked, or the other project is not open or does not
    ///   list the worktree.
    package func otherHalf(of workspace: WorkspaceModel) -> LinkedWorkspacePlace? {
        guard let link = link(of: workspace), let other = link.others(than: workspace.path).first,
            let store = project(at: other.projectRoot), let model = store.listedWorkspace(at: other.worktree)
        else { return nil }
        return LinkedWorkspacePlace(project: store, workspace: model)
    }

    /// Returns the half of the child's pair that `project` lists, or `nil` when it has none there.
    private func half(of child: WorkspaceModel, in project: ProjectStore) -> WorkspaceModel? {
        guard let link = link(of: child) else { return nil }
        let root = PathKey.normalized(project.project.root)
        guard let member = link.members.first(where: { PathKey.normalized($0.projectRoot) == root }) else {
            return nil
        }
        return project.listedWorkspace(at: member.worktree)
    }
}

extension ProjectStore {
    /// The workspace at `path`, compared as git and Foundation spell folders.
    package func listedWorkspace(at path: URL) -> WorkspaceModel? {
        let key = PathKey.normalized(path)
        return workspaces.first { PathKey.normalized($0.path) == key }
    }
}
