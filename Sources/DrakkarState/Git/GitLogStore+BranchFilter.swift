/// A plain click on a branch of the tree and the Branch filter around it.
struct BranchClick {
    var branch: LogBranch
    var before: [LogBranch]
    var after: [LogBranch]
}

extension GitLogStore {
    /// Filters by `branch` alone on a plain click in the tree, or clears the filter when it is the branch filtered by.
    package func clickBranch(_ branch: LogBranch) {
        let before = filters.branches
        let after = before == [branch] ? [] : [branch]
        filters.branches = after
        lastBranchClick = BranchClick(branch: branch, before: before, after: after)
    }

    /// Adds `branch` to the Branch filter on a double-click in the tree; a branch in it already stays as it is.
    ///
    /// The first click of the double-click replaced the filter or cleared it: that is taken back first, so the
    /// gesture only ever adds.
    package func addBranch(_ branch: LogBranch) {
        var added = filters
        if let click = lastBranchClick, click.branch == branch, click.after == filters.branches {
            added.branches = click.before
        }
        lastBranchClick = nil
        if !added.contains(branch) { added.branches.append(branch) }
        filters = added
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
