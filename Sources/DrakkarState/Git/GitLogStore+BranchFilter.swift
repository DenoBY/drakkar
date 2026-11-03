extension GitLogStore {
    /// Adds `branch` to the Branch filter on a double-click in the tree; a branch in it already stays as it is.
    package func addBranch(_ branch: LogBranch) {
        guard !filters.contains(branch) else { return }
        filters.branches.append(branch)
    }

    /// Applies a press on a branch of the Branch popover: one of several in the filter leaves it, any other
    /// becomes the filter alone.
    package func chooseBranch(_ branch: LogBranch) {
        var chosen = filters
        if chosen.branches.count > 1, chosen.contains(branch) {
            chosen.branches.removeAll { $0.covers(branch) }
        } else {
            chosen.branches = [branch]
        }
        filters = chosen
    }
}
