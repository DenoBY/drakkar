/// The branches picked in the tree for Delete, apart from the Branch filter: a click picks one, a ⇧-click picks a
/// range and a ⌘-click adds or removes one, all without touching the log.
///
/// Kept as branches rather than rows: the rows are built again on every reload and every fold.
package struct BranchTreeSelection: Equatable {
    package private(set) var keys: Set<BranchKey> = []
    /// Where a ⇧-click's range starts: the branch last clicked or ⌘-clicked.
    package private(set) var anchor: BranchKey?
    /// The HEAD row is picked, always alone: it is no branch to delete with others.
    package private(set) var isHeadPicked = false

    package init() {}

    /// A click or a right click on an unpicked branch: that branch alone.
    package mutating func pick(_ key: BranchKey) {
        keys = [key]
        anchor = key
        isHeadPicked = false
    }

    /// A click on the HEAD row, with or without ⇧ and ⌘: that row alone.
    package mutating func pickHead() {
        keys = []
        anchor = nil
        isHeadPicked = true
    }

    /// A ⇧-click: the branches shown from the anchor to `key`, both in; the anchor stays.
    ///
    /// With the anchor not shown, folded away or gone, `key` alone, which becomes the anchor.
    ///
    /// - Parameters:
    ///   - key: The branch ⇧-clicked.
    ///   - shown: The branches of the rows shown, top to bottom.
    package mutating func extend(to key: BranchKey, shown: [BranchKey]) {
        guard let anchor, let from = shown.firstIndex(of: anchor), let to = shown.firstIndex(of: key) else {
            pick(key)
            return
        }
        keys = Set(shown[min(from, to)...max(from, to)])
    }

    /// A ⌘-click: adds `key`, or removes it when picked; it becomes the anchor either way.
    package mutating func toggle(_ key: BranchKey) {
        if keys.remove(key) == nil { keys.insert(key) }
        anchor = key
        isHeadPicked = false
    }

    /// Drops the branches no longer in the repositories, after a reload.
    package mutating func keep(only existing: Set<BranchKey>) {
        keys.formIntersection(existing)
        if let anchor, !existing.contains(anchor) { self.anchor = nil }
    }
}
