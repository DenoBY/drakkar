/// Whether a folding group of each working copy is open, while Drakkar runs: UNVERSIONED, SYNCED FILES.
///
/// Review and the Commit window each keep their own, one per group. Nothing is saved: a group left open
/// would bring back the wall of files on the next launch, which the group is there to fold away.
package nonisolated struct CopyFolds: Sendable, Hashable {
    /// Open or closed by copy key (the normalized path of the copy).
    private var open: [String: Bool] = [:]

    package init() {}

    /// True when the group of the copy keyed `copy` is open; a group never folded starts closed.
    package func isOpen(in copy: String) -> Bool {
        open[copy] ?? false
    }

    /// Opens or closes the group of the copy keyed `copy`.
    package mutating func set(_ isOpen: Bool, in copy: String) {
        open[copy] = isOpen
    }

    /// Forgets the group of the copy keyed `copy`: it starts closed again.
    package mutating func forget(_ copy: String) {
        open[copy] = nil
    }
}
