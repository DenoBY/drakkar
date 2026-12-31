import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// What the workspaces of a folder of several repositories take from the app: their records, and the settings and
/// preferences an Add of a project reads.
@MainActor
protocol WorkspaceGroupsApp: AnyObject {
    var settings: Settings { get }
    /// What is kept about each project.
    var preferencesApp: any SavedPreferencesApp { get }
    /// The app's workspaces of several repositories.
    var groupsApp: any ProjectGroupsApp { get }
}

extension AppStore: WorkspaceGroupsApp {}

/// A hidden store of a repository of a folder of several, as the folder's workspaces reach it.
@MainActor
protocol ProjectMember: AnyObject {
    /// The member's copies, tabs and services.
    var model: ProjectModel { get }
    /// The watch on the member's folder.
    var watch: ProjectWatch { get }
    /// The member's workspace settings: the setup its worktree of a workspace runs.
    var settings: WorkspaceSettingsState { get }
    /// Refreshes what a batch of events inside the member's folder can change.
    func takeEvents(_ events: [FileEvent])
}

extension ProjectStore: ProjectMember {}

/// What the workspaces of a folder of several repositories need from the project.
@MainActor
protocol WorkspaceGroupsDelegate: AnyObject {
    /// The hidden stores of the repositories of the folder.
    var projectMembers: [any ProjectMember] { get }
    var notice: ProjectNotice? { get set }
    func recordWorkspaceEvent(_ event: BacklogEvent)
    /// Puts a row per workspace in a root without git, which no worktree list names.
    func listGroups(_ groups: [WorkspaceGroup], present: [String: Bool])
    /// True while a Merge or removal of `workspace` runs, which refuses an Add.
    func isBeingFinished(_ workspace: WorkspaceModel) -> Bool
}

extension ProjectStore: WorkspaceGroupsDelegate {
    var projectMembers: [any ProjectMember] { members }

    func listGroups(_ groups: [WorkspaceGroup], present: [String: Bool]) {
        worktrees.listGroups(groups, present: present)
    }

    func isBeingFinished(_ workspace: WorkspaceModel) -> Bool {
        removals.finishingByUser.contains(PathKey.normalized(workspace.path))
    }
}

/// The workspaces of a folder of several repositories: their records, made again from the markers of the projects'
/// worktrees, the Adds of projects to them and the events of the projects' folders, which go to the members; and
/// what they hold meanwhile: the creations not saved yet, the Adds under way, and the reads of the members their
/// records wait for.
@MainActor
@Observable
package final class WorkspaceGroups {
    /// A worktree whose marker names a workspace of several repositories, with that marker.
    typealias Marked = (entry: ClassifiedWorktree, marker: DrakkarWorktreeMarker)

    /// Projects being added to a workspace of several repositories, by the workspace's id and the project.
    @ObservationIgnored private var adding: Set<String> = []
    /// Reads of members under way (``ProjectStore/loadMembers(_:)``): the records of workspaces of several
    /// repositories are made again from every member once they end, not on each member's list.
    @ObservationIgnored private var membersLoading = 0
    /// Workspaces of several repositories being made, or rolled back, by id.
    ///
    /// No record is made from their markers, which a project's list may name before the creation is over:
    /// only the creation writes one.
    @ObservationIgnored private var unsaved: Set<UUID> = []
    /// How many inventories the records of workspaces of several repositories were made from so far.
    @ObservationIgnored private(set) var recoveryReads = 0
    /// The project whose workspaces these are.
    @ObservationIgnored weak var delegate: (any WorkspaceGroupsDelegate)?
    /// The project's copies, tabs and services.
    let model: ProjectModel
    /// The watch on the project's folder: the worktree list the records are made from.
    let watch: ProjectWatch
    /// The workspaces of the folder of several this project is a hidden member of; `nil` for a project with a window.
    @ObservationIgnored weak let owner: WorkspaceGroups?
    @ObservationIgnored weak let app: (any WorkspaceGroupsApp)?

    init(
        model: ProjectModel,
        watch: ProjectWatch,
        owner: WorkspaceGroups?,
        app: (any WorkspaceGroupsApp)?
    ) {
        self.model = model
        self.watch = watch
        self.owner = owner
        self.app = app
    }

    /// The hidden stores of the repositories of the folder, in the order of ``RepositoryState/projects``.
    var members: [any ProjectMember] { delegate?.projectMembers ?? [] }

    // MARK: - Models

    /// The workspaces of this folder of several repositories, in creation order; empty for any other
    /// project and for a member.
    package var workspaceGroups: [WorkspaceGroup] {
        guard owner == nil, case .multiRepo = model.repository else { return [] }
        return app?.groupsApp.workspaceGroups(of: model.project.root) ?? []
    }

    /// Returns the workspace of several repositories `workspace` is, `nil` for any other copy.
    package func workspaceGroup(of workspace: WorkspaceModel) -> WorkspaceGroup? {
        let key = PathKey.normalized(workspace.path)
        return workspaceGroups.first { group in
            group.id == workspace.record.groupID || PathKey.normalized(group.folder) == key
        }
    }

    func markedID(of workspace: WorkspaceModel) -> UUID? {
        workspaceGroup(of: workspace)?.id ?? workspace.record.id
    }

    /// `$DRAKKAR_PROJECTS` of the workspace of several repositories whose folder, or one of whose projects'
    /// worktrees, is at `path`: its projects as its record names them now, in the folder's order; `nil` for
    /// any other place.
    func groupProjectNames(at path: URL) -> [String]? {
        let root = owner ?? self
        let key = PathKey.normalized(path)
        guard
            let group = root.workspaceGroups.first(where: { group in
                PathKey.normalized(group.folder) == key
                    || group.members.contains { PathKey.normalized($0.worktree) == key }
            })
        else { return nil }
        return group.projectNames(in: root.model.repository.projects.map(\.path))
    }

    /// The workspace of several repositories one of whose projects' worktrees is at `path`, as its row
    /// model; `nil` when no workspace has a project there.
    func groupWorkspace(withMemberAt path: URL) -> WorkspaceModel? {
        let key = PathKey.normalized(path)
        guard
            let group = workspaceGroups.first(where: { group in
                group.members.contains { PathKey.normalized($0.worktree) == key }
            })
        else { return nil }
        let folder = PathKey.normalized(group.folder)
        return model.workspaces.first { PathKey.normalized($0.path) == folder }
    }

    /// True for a worktree the workspace of a folder of several repositories made, in a project opened in
    /// a window of its own: its row is the folder's, and nothing here may remove it or its agents' copies.
    func isOthersGroupWorktree(_ entry: ClassifiedWorktree) -> Bool {
        owner == nil && model.repository.projects.isEmpty && entry.marker?.groupID != nil
    }

    func isBeingRestored(_ entry: ClassifiedWorktree) -> Bool {
        entry.marker?.groupID.map { app?.groupsApp.isBeingRestored($0) == true } ?? false
    }

    func isRowBeingRestored(_ entry: ClassifiedWorktree) -> Bool {
        let isShownInAWindow = owner == nil
        return isShownInAWindow && isBeingRestored(entry)
    }

    /// The branch of a project's main checkout, as its store last read it: a new worktree's default base.
    func mainBranch(of root: URL) -> String {
        if PathKey.normalized(root) == PathKey.normalized(model.project.root) { return model.main.branch ?? "HEAD" }
        let key = PathKey.normalized(root)
        return members.first { PathKey.normalized($0.model.project.root) == key }?.model.main.branch ?? "HEAD"
    }

    // MARK: - Creations

    /// Notes that the workspace `id` is being made: its markers make no record until ``noteSaved(_:)``.
    func noteUnsaved(_ id: UUID) {
        unsaved.insert(id)
    }

    /// Notes that the creation of the workspace `id` wrote its record.
    func noteSaved(_ id: UUID) {
        unsaved.remove(id)
    }

    // MARK: - Adds

    /// Holds the Add of the project at `root` to the workspace `id`; false when one is under way already.
    func startAdding(_ root: URL, to id: UUID) -> Bool {
        adding.insert(Self.addingKey(root, to: id)).inserted
    }

    /// Lets go of the Add of the project at `root` to the workspace `id`.
    func endAdding(_ root: URL, to id: UUID) {
        adding.remove(Self.addingKey(root, to: id))
    }

    /// True while a project is added to the workspace of several repositories `id`.
    func isAddingProject(to id: UUID) -> Bool {
        let prefix = Self.addingKey(nil, to: id)
        return adding.contains { $0.hasPrefix(prefix) }
    }

    /// The key of ``adding`` for an Add of the project at `root` to the workspace `id`; with no root, what every
    /// Add to that workspace starts with.
    private static func addingKey(_ root: URL?, to id: UUID) -> String {
        "\(id.uuidString) " + (root.map(PathKey.normalized) ?? "")
    }

    // MARK: - Members

    /// True while members are read: each one's list waits for the one pass after all of them.
    var isLoadingMembers: Bool {
        membersLoading > 0
    }

    /// Notes that a read of members began.
    func startLoadingMembers() {
        membersLoading += 1
    }

    /// Notes that a read of members ended.
    func endLoadingMembers() {
        membersLoading -= 1
    }

    // MARK: - Recovery

    /// The worktrees of `inventories` whose markers make records, by the workspace they name.
    ///
    /// - Parameters:
    ///   - inventories: The lists of the stores whose markers are read, as they last listed them.
    ///   - present: Whether the worktrees' folders are there: only one surely there makes a record.
    /// - Returns: The marked worktrees by the id of their workspace.
    func recoverable(in inventories: [Inventory?], present: [String: Bool]) -> [UUID: [Marked]] {
        recoveryReads += inventories.count
        var found: [UUID: [Marked]] = [:]
        for inventory in inventories {
            for entry in inventory?.entries ?? [] {
                // A worktree just removed may still be in a list read before.
                // An Add under way decides itself whether its worktree joins the record.
                guard let marker = entry.marker, let id = marker.groupID, marker.createdBy != .subagent,
                    !unsaved.contains(id), !isBeingRestored(entry), !entry.worktree.isPrunable,
                    !adding.contains(Self.addingKey(URL(filePath: marker.projectRoot), to: id)),
                    present[PathKey.normalized(entry.worktree.path)] == true
                else { continue }
                found[id, default: []].append((entry, marker))
            }
        }
        return found
    }
}
