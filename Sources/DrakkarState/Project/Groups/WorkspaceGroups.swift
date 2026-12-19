import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// What the workspaces of a folder of several repositories hold while they are made, added to and found again: the
/// creations not saved yet, the Adds of projects under way, and the reads of the members their records wait for.
@MainActor
@Observable
final class WorkspaceGroups {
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
                    !unsaved.contains(id), !entry.worktree.isPrunable,
                    !adding.contains(Self.addingKey(URL(filePath: marker.projectRoot), to: id)),
                    present[PathKey.normalized(entry.worktree.path)] == true
                else { continue }
                found[id, default: []].append((entry, marker))
            }
        }
        return found
    }
}
