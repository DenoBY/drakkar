import DrakkarModel
import DrakkarServices
import Foundation

/// Why a local branch must not be renamed now.
package enum BranchRenameRefusal: Sendable, Hashable {
    /// The project's main branch, which Merge and new workspaces start from.
    case mainBranch(String)
    /// An agent works in the copy that has the branch checked out, or waits for the user there.
    case agent(workspace: String, needsYou: Bool)
    /// Another copy has the branch checked out too; `project` names the project of a workspace of several
    /// repositories, `nil` for a single one.
    case checkedOut(branch: String, holder: String, project: String?)

    /// The sentence of a tooltip or a red line.
    ///
    /// `An agent in fix-reattach is working. Rename the branch when it stops.`
    package var sentence: String {
        switch self {
        case .mainBranch(let name): "\(name) is the main branch: Merge and new workspaces start from it."
        case .agent(let workspace, let needsYou):
            "An agent in \(workspace) \(needsYou ? "needs you" : "is working"). Rename the branch when it stops."
        case .checkedOut(let branch, let holder, let project):
            "\(branch) is checked out in \(holder) too" + (project.map { ", in \($0)" } ?? "") + "."
        }
    }

    /// The short note of a menu item: `main branch`, `agent is working`, `checked out in ws-2`.
    package var note: String {
        switch self {
        case .mainBranch: "main branch"
        case .agent(_, let needsYou): needsYou ? "agent needs you" : "agent is working"
        case .checkedOut(_, let holder, _): "checked out in \(holder)"
        }
    }
}

/// Where a local branch is checked out, as renaming it has to treat it.
enum BranchRenameHolder: Equatable {
    /// In no worktree.
    case nowhere
    /// In the main checkout.
    case main
    /// In a workspace, an agent's copy or another worktree, whose marker follows the new name.
    case copy(WorkspaceModel)
    /// In a project of the workspace `workspace` of several repositories, which the folder's store `root` lists:
    /// every project's branch is renamed, all or none.
    case group(root: ProjectStore, workspace: WorkspaceModel)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.nowhere, .nowhere), (.main, .main): true
        case (.copy(let left), .copy(let right)): left === right
        case (.group(let leftRoot, let left), .group(let rightRoot, let right)):
            leftRoot === rightRoot && left === right
        default: false
        }
    }
}

/// A repository a branch name is checked in.
struct BranchNamePlace {
    /// The project a taken name's sentence names; `nil` for a branch of one repository.
    var project: String?
    var folder: URL
    /// The branch of the project's main checkout, which the name must not be; `nil` for none.
    var mainBranch: String?
    /// True when origin must not have the name either.
    var checksOrigin: Bool
}

/// The rules Push and Rename share for a branch's name and for when it may change: one check of the name here
/// and on origin, one refusal while the branch is in use, one rename of a workspace of several repositories.
extension ProjectStore {
    /// The remote a branch is pushed to and renamed on.
    static let originRemote = "origin"

    /// True for the project's main branch: the one `origin/HEAD` names, else `main` or `master` until that is
    /// read.
    package func isMainBranch(_ name: String) -> Bool {
        BranchFavourites.defaults(defaultBranch: gitState.defaultBranch, remote: ProjectGitState.favouritesRemote)
            .contains("refs/heads/\(name)")
    }

    /// Returns why the branch checked out in `workspace`, a copy this store lists, must not be renamed now; `nil`
    /// when it may.
    ///
    /// An agent working in the copy, or waiting for the user, would find its branch gone under it: one in a tab,
    /// or a subagent in its own copy (``AgentCopies/runsAgent(_:)``). Another copy
    /// with the branch checked out would be left on a name that no longer exists. In a workspace of several
    /// repositories that holds for every project, and the refusal names the project. A member of a folder of
    /// several has no tabs: its agents run in the folder's, its main checkout's in the folder's main tabs.
    package func renameRefusal(of workspace: WorkspaceModel) -> BranchRenameRefusal? {
        guard let branch = workspace.branch else { return nil }
        let root = owner ?? self
        let place = workspace.isMain ? root.main : workspace
        let busy = root.tabs(for: place).flatMap(\.orderedPanes).filter { $0.kind.isAgent && $0.displayStatus.isBusy }
        if !busy.isEmpty {
            return .agent(workspace: place.name, needsYou: busy.contains { $0.displayStatus == .needsYou })
        }
        // A subagent's copy has no tabs of its own: its agent works there out of their sight.
        if !workspace.isMain, agentCopies.runsAgent(workspace) {
            return .agent(workspace: workspace.name, needsYou: false)
        }
        if !workspace.isMain, groups.workspaceGroup(of: workspace) != nil {
            for member in groupMembers(of: workspace) {
                let store = member.store
                let holder = ([store.main] + store.copies).first { $0 !== member.worktree && $0.branch == branch }
                if let holder { return .checkedOut(branch: branch, holder: holder.name, project: member.place.name) }
            }
            return nil
        }
        let holder = ([main] + copies).first { $0 !== workspace && $0.branch == branch }
        return holder.map { .checkedOut(branch: branch, holder: $0.name, project: nil) }
    }

    /// Returns why the local branch `name` of this repository must not be renamed now, `nil` when it may: it is
    /// the main branch, or the copy that has it checked out refuses (``renameRefusal(of:)``), a workspace of
    /// several repositories as a whole.
    package func renameRefusal(ofBranch name: String) -> BranchRenameRefusal? {
        if isMainBranch(name) { return .mainBranch(name) }
        switch renameHolder(of: name) {
        case .nowhere: return nil
        case .main: return renameRefusal(of: main)
        case .copy(let copy): return renameRefusal(of: copy)
        case .group(let root, let workspace): return root.renameRefusal(of: workspace)
        }
    }

    /// Where the local branch `name` of this repository is checked out.
    func renameHolder(of name: String) -> BranchRenameHolder {
        if main.branch == name { return .main }
        guard let copy = copies.first(where: { $0.branch == name }) else { return .nowhere }
        let root = owner ?? self
        if let workspace = root.groups.groupWorkspace(withMemberAt: copy.path) {
            return .group(root: root, workspace: workspace)
        }
        // A folder that is a repository itself lists its own worktree of the workspace as the workspace's row.
        if root === self, groups.workspaceGroup(of: copy) != nil, workspaces.contains(where: { $0 === copy }) {
            return .group(root: root, workspace: copy)
        }
        return .copy(copy)
    }

    /// Checks whether `name` can be a branch in every one of `places`, here and, where a place says so, on
    /// origin; a taken name names the place that has it, with a name free in all of them.
    ///
    /// - Parameters:
    ///   - name: The new name.
    ///   - current: The branch's name now: kept, it is not taken by the branch itself.
    ///   - places: The repositories the branch is in.
    /// - Returns: The check; `.free` when git could not tell, as the rename checks again and fails on its own.
    func checkBranchName(_ name: String, renaming current: String?, in places: [BranchNamePlace]) async
        -> PushNameCheck
    {
        guard !name.isEmpty, BranchName.isValid(name) else { return .invalid }
        if places.contains(where: { $0.mainBranch == name }) { return .mainBranch }
        let git = services.git
        do {
            if name != current {
                for place in places {
                    guard try await git.branchExists(name, in: place.folder) else { continue }
                    let free = try await freeBranchName(near: name, in: places)
                    return .takenLocally(suggestion: free, project: place.project)
                }
            }
            for place in places where place.checksOrigin {
                guard try await git.remoteBranchExists(name, remote: Self.originRemote, in: place.folder) else {
                    continue
                }
                let free = try await freeBranchName(near: name, in: places)
                return .takenOnOrigin(suggestion: free, project: place.project)
            }
            return .free
        } catch {
            Self.log.error("Checking a branch name failed", error: error)
            return .free
        }
    }

    /// Returns `name-2`, `name-3`… up to `name-9`, the first free in every place, here and where it says so on
    /// origin.
    private func freeBranchName(near name: String, in places: [BranchNamePlace]) async throws -> String? {
        let git = services.git
        for number in 2...9 {
            let candidate = "\(name)-\(number)"
            var free = true
            for place in places where free {
                if try await git.branchExists(candidate, in: place.folder) {
                    free = false
                } else if place.checksOrigin {
                    free = !(try await git.remoteBranchExists(candidate, remote: Self.originRemote, in: place.folder))
                }
            }
            if free { return candidate }
        }
        return nil
    }

    /// The projects of `workspace`, a workspace of this folder of several repositories, when every project its
    /// record names is listed and on `branch`; `nil` otherwise, as renaming some of them would split it.
    func groupMembers(of workspace: WorkspaceModel, allOn branch: String) -> [GroupMember]? {
        let members = groupMembers(of: workspace)
        guard workspace.branch == branch, let group = groups.workspaceGroup(of: workspace),
            members.count == group.members.count, members.allSatisfy({ $0.worktree.branch == branch })
        else { return nil }
        return members
    }

    /// Renames the branch of every project of `workspace`, a workspace of this folder of several repositories,
    /// from `current` to `name`, its record with it.
    ///
    /// A rename git refuses halfway puts the projects already renamed back, so the workspace keeps one branch.
    ///
    /// - Parameters:
    ///   - workspace: The workspace's row.
    ///   - members: Its projects, from ``groupMembers(of:allOn:)``.
    ///   - current: The branch's name now.
    ///   - name: Its new name.
    /// - Throws: git's error when a rename fails; the projects renamed before it have their old name again.
    func renameGroupBranch(of workspace: WorkspaceModel, members: [GroupMember], from current: String, to name: String)
        async throws
    {
        var renamed: [GroupMember] = []
        do {
            for member in members {
                try await member.store.worktrees.renameBranch(of: member.worktree, from: current, to: name)
                renamed.append(member)
            }
        } catch {
            for member in renamed.reversed() {
                do {
                    try await member.store.worktrees.renameBranch(of: member.worktree, from: name, to: current)
                } catch {
                    Self.log.error("Renaming a branch back failed", error: error)
                }
            }
            throw error
        }
        // A project added later takes the record's branch; the row of a root without git shows it.
        if var record = groups.workspaceGroup(of: workspace) {
            record.branch = name
            app?.groupsApp.keepGroup(record)
        }
        workspace.update(branch: name)
    }

    /// Reads what origin has of the local branch `name` for Rename on origin too: the branch there it renames,
    /// its upstream's when it tracks a branch of origin that origin had at the last fetch.
    ///
    /// An upstream on origin's main branch is never renamed there, as deleting it would take the branch Merge
    /// and new workspaces start from away from everyone: a branch made from `origin/main` tracks it.
    ///
    /// - Parameters:
    ///   - name: The local branch.
    ///   - folder: Any worktree of the repository.
    /// - Returns: The facts; no branch on origin to rename when there is none or it is the main branch.
    /// - Throws: git's error reading the config or the refs.
    func originBranch(of name: String, in folder: URL) async throws -> BranchOriginFacts {
        let git = services.git
        guard let tracking = try await git.tracking(of: name, in: folder) else { return BranchOriginFacts() }
        let prefix = "refs/heads/"
        guard tracking.remote == Self.originRemote, tracking.merge.hasPrefix(prefix) else {
            return BranchOriginFacts(tracking: tracking)
        }
        let branch = String(tracking.merge.dropFirst(prefix.count))
        if isMainBranch(branch) {
            return BranchOriginFacts(tracking: tracking, keptMain: "\(Self.originRemote)/\(branch)")
        }
        let exists = try await git.remoteBranchExists(branch, remote: Self.originRemote, in: folder)
        return BranchOriginFacts(branch: exists ? branch : nil, tracking: tracking)
    }
}
