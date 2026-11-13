import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A change of the workspaces of several repositories a host keeps, record by record: one client's change never
/// undoes another's.
package struct WorkspaceGroupsChange: Codable, Hashable, Sendable {
    /// Records to keep: each in place of the one with its id, or after the rest.
    package var put: [WorkspaceGroup]
    /// Ids of records to drop.
    package var removed: [UUID]

    package init(put: [WorkspaceGroup] = [], removed: [UUID] = []) {
        self.put = put
        self.removed = removed
    }

    /// `groups` with the change laid over them.
    package func applied(to groups: [WorkspaceGroup]) -> [WorkspaceGroup] {
        let dropped = Set(removed)
        var result = groups.filter { !dropped.contains($0.id) }
        for group in put where !dropped.contains(group.id) {
            if let index = result.firstIndex(where: { $0.id == group.id }) {
                result[index] = group
            } else {
                result.append(group)
            }
        }
        return result
    }
}
