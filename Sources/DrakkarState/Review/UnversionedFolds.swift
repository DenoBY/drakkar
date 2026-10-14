/// Whether the UNVERSIONED group of each working copy is open, while Drakkar runs.
///
/// Review and the Commit window each keep their own. Nothing is saved: a group left open would bring back
/// the wall of untracked files on the next launch, which the group is there to fold away.
package nonisolated struct UnversionedFolds: Sendable, Hashable {
    /// Open or closed by copy key (the normalized path of the copy).
    private var open: [String: Bool] = [:]

    package init() {}

    /// True when the group of the copy keyed `copy` is open; a group never folded starts closed.
    package func isOpen(in copy: String) -> Bool {
        open[copy] ?? false
    }

    /// True once the group of the copy keyed `copy` was opened or closed.
    package func isSet(in copy: String) -> Bool {
        open[copy] != nil
    }

    /// Opens or closes the group of the copy keyed `copy`.
    package mutating func set(_ isOpen: Bool, in copy: String) {
        open[copy] = isOpen
    }
}
