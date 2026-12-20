import DrakkarModel
import Observation

/// A row of the Git log's branches column: HEAD, Local and Remote, a folder, a project of a folder of several, a
/// branch.
package struct BranchTreeRow: Sendable, Equatable {
    /// The icon left of the title.
    package enum Icon: Sendable, Equatable {
        case folder
        case branch
    }

    package var title: String
    package var depth: Int
    package var icon: Icon?
    /// The ref a double-click filters by.
    package var ref: String?
    /// The project of a folder of several repositories the ref is of.
    package var project: String?
    /// Text at the right end, muted: a project's current branch.
    package var detail: String?
    /// A project of a folder of several: its name stands out.
    package var isProject = false
    /// Local, Remote or a folder in them: a click folds it.
    ///
    /// Folders are keyed `Local/feature`, `Remote/origin`.
    package var group: String?
    package var isOpen = true
    /// The branch of a branch row, which the right click can make a favourite.
    package var branch: BranchRef?
    package var isFavourite = false
    /// The HEAD row on top: picked and filtered by as a branch, without a branch's menu.
    package var isHead = false

    package init(title: String, depth: Int, icon: Icon?, ref: String?, group: String? = nil, isOpen: Bool = true) {
        self.title = title
        self.depth = depth
        self.icon = icon
        self.ref = ref
        self.group = group
        self.isOpen = isOpen
    }

    /// The HEAD row on top, which filters by `HEAD`.
    package static func head(_ title: String) -> BranchTreeRow {
        var row = BranchTreeRow(title: title, depth: 0, icon: nil, ref: LogBranch.head)
        row.isHead = true
        return row
    }

    /// The branch of a branch row as the selection keeps it; `nil` for HEAD, groups, folders and projects.
    package var key: BranchKey? {
        branch.map { BranchKey(project: project, ref: $0.fullName) }
    }
}

/// The Git log's branches column: its rows and the groups the user opened or closed.
@Observable
package final class GitLogBranchTree {
    /// Branch tree groups the user opened (true) or closed (false); the others keep their default.
    private var folds: [String: Bool] = [:]
    @ObservationIgnored private let store: GitLogStore

    package init(store: GitLogStore) {
        self.store = store
    }

    /// True when `group` shows its rows: as the user left it, else as it starts.
    package func isOpen(_ group: String) -> Bool {
        folds[group] ?? store.opensByDefault(group)
    }

    /// Opens `group` when closed, closes it when open.
    package func toggle(group: String) {
        folds[group] = !isOpen(group)
    }

    /// The rows of the column, top to bottom.
    package func rows() -> [BranchTreeRow] {
        store.isMultiRepo ? projectTreeRows() : treeRows()
    }

    /// The branch tree of a folder of several repositories: each project with its branch, opening to its
    /// local branches and Remote.
    private func projectTreeRows() -> [BranchTreeRow] {
        var rows = [BranchTreeRow.head("HEAD of each project")]
        for logProject in store.projects {
            let name = logProject.name
            let key = GitLogStore.projectGroup + name
            var row = BranchTreeRow(title: name, depth: 0, icon: .folder, ref: nil, group: key, isOpen: isOpen(key))
            row.detail = logProject.refs.first { $0.kind == .local && $0.isCurrent }?.name
            row.isProject = true
            rows.append(row)
            guard isOpen(key) else { continue }
            let owner = store.store(of: name)
            let locals = logProject.refs.filter { $0.kind == .local }
            let parts = owner?.gitState.favouritesFirst(locals) ?? (favourites: [], others: locals)
            rows += parts.favourites.map { branchRow($0, title: $0.name, depth: 1, project: name, owner: owner) }
            rows += folderRows(parts.others, depth: 1, groups: key + "/Local", project: name, owner: owner)
            let remotes = logProject.refs.filter { $0.kind == .remote }
            guard !remotes.isEmpty else { continue }
            let remoteKey = key + "/Remote"
            rows.append(
                BranchTreeRow(
                    title: "Remote",
                    depth: 1,
                    icon: nil,
                    ref: nil,
                    group: remoteKey,
                    isOpen: isOpen(remoteKey)
                )
            )
            guard isOpen(remoteKey) else { continue }
            let byRemote = Dictionary(grouping: remotes) {
                GitText.remoteBranch($0.name, remotes: logProject.remotes).remote
            }
            for remote in byRemote.keys.sorted() {
                let folderKey = "\(remoteKey)/\(remote)"
                rows.append(
                    BranchTreeRow(
                        title: remote,
                        depth: 2,
                        icon: .folder,
                        ref: nil,
                        group: folderKey,
                        isOpen: isOpen(folderKey)
                    )
                )
                guard isOpen(folderKey) else { continue }
                for ref in byRemote[remote] ?? [] {
                    let title = GitText.remoteBranch(ref.name, remotes: logProject.remotes).branch
                    rows.append(branchRow(ref, title: title, depth: 3, project: name, owner: owner))
                }
            }
        }
        return rows
    }

    private func treeRows() -> [BranchTreeRow] {
        let refs = store.refs
        let owner = store.project
        var rows = [BranchTreeRow.head("HEAD (current branch)")]
        let locals = refs.filter { $0.kind == .local }
        // Favourites lead Local and Remote under their full name, out of their folder, as in the branch menu.
        if !locals.isEmpty {
            rows.append(
                BranchTreeRow(title: "Local", depth: 0, icon: nil, ref: nil, group: "Local", isOpen: isOpen("Local"))
            )
            if isOpen("Local") {
                let parts = owner?.gitState.favouritesFirst(locals) ?? (favourites: [], others: locals)
                rows += parts.favourites.map { branchRow($0, title: $0.name, depth: 1) }
                rows += folderRows(parts.others, depth: 1)
            }
        }
        let remotes = refs.filter { $0.kind == .remote }
        if !remotes.isEmpty {
            rows.append(
                BranchTreeRow(title: "Remote", depth: 0, icon: nil, ref: nil, group: "Remote", isOpen: isOpen("Remote"))
            )
            if isOpen("Remote") {
                let parts = owner?.gitState.favouritesFirst(remotes) ?? (favourites: [], others: remotes)
                rows += parts.favourites.map { branchRow($0, title: $0.name, depth: 1) }
                let known = store.remotes
                let byRemote = Dictionary(grouping: parts.others) {
                    GitText.remoteBranch($0.name, remotes: known).remote
                }
                for remote in byRemote.keys.sorted() {
                    let key = "Remote/\(remote)"
                    rows.append(
                        BranchTreeRow(title: remote, depth: 1, icon: .folder, ref: nil, group: key, isOpen: isOpen(key))
                    )
                    if !isOpen(key) { continue }
                    for ref in byRemote[remote] ?? [] {
                        let title = GitText.remoteBranch(ref.name, remotes: known).branch
                        rows.append(branchRow(ref, title: title, depth: 2))
                    }
                }
            }
        }
        return rows
    }

    /// Local branches grouped by the folder before their first slash: `feature/x` under `feature`.
    ///
    /// - Parameters:
    ///   - branches: The branches, in the order shown.
    ///   - depth: The depth of the folders and of the branches outside one.
    ///   - groups: The start of the folders' keys: `Local`, or `Project/web/Local` for a project's.
    ///   - name: The project of a folder of several the branches are of.
    ///   - owner: The store that keeps the project's favourites.
    /// - Returns: The rows, the branches of open folders under them.
    private func folderRows(
        _ branches: [BranchRef],
        depth: Int,
        groups: String = "Local",
        project name: String? = nil,
        owner: ProjectStore? = nil
    ) -> [BranchTreeRow] {
        var rows: [BranchTreeRow] = []
        var folders: [String: [BranchRef]] = [:]
        var order: [(name: String, leaf: BranchRef?)] = []
        for branch in branches {
            if let slash = branch.name.firstIndex(of: "/") {
                let folder = String(branch.name[..<slash])
                if folders[folder] == nil { order.append((folder, nil)) }
                folders[folder, default: []].append(branch)
            } else {
                order.append((branch.name, branch))
            }
        }
        for item in order {
            if let leaf = item.leaf {
                rows.append(branchRow(leaf, title: leaf.name, depth: depth, project: name, owner: owner))
                continue
            }
            let key = "\(groups)/\(item.name)"
            rows.append(
                BranchTreeRow(title: item.name, depth: depth, icon: .folder, ref: nil, group: key, isOpen: isOpen(key))
            )
            if !isOpen(key) { continue }
            for branch in folders[item.name] ?? [] {
                let title = String(branch.name.dropFirst(item.name.count + 1))
                rows.append(branchRow(branch, title: title, depth: depth + 1, project: name, owner: owner))
            }
        }
        return rows
    }

    private func branchRow(
        _ branch: BranchRef,
        title: String,
        depth: Int,
        project name: String? = nil,
        owner: ProjectStore? = nil
    ) -> BranchTreeRow {
        var row = BranchTreeRow(title: title, depth: depth, icon: .branch, ref: branch.name)
        row.branch = branch
        row.project = name
        row.isFavourite = (owner ?? store.project)?.gitState.isFavourite(branch) ?? false
        return row
    }
}
