/// A filter chip of the Git log's bar, in the bar's order.
package enum GitLogChip: CaseIterable, Sendable, Hashable {
    /// First, in a folder of several repositories only.
    case project
    case branch
    case user
    case date
    case paths
}
