import DrakkarState

/// Where the menu of one branch opens (``GitFeature/branchActions(_:ref:in:)``).
enum BranchMenuPlace {
    /// The `›` of a branch row in the branch menu.
    case branchMenu
    /// A right click on the branch `key` in the Git log `log`.
    ///
    /// The log shows the branch already, so the menu has no Show in Git log, and the log's panel deletes it.
    case gitLog(GitLogStore, BranchKey)
}
