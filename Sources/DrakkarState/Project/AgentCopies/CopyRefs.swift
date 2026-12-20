import DrakkarModel
import Foundation

/// The refs that one read of copies' work shares: one `git for-each-ref` for all of them.
struct CopyRefs {
    /// The number of the read, in the order reads started (``AgentCopies/readRefs()``).
    let number: Int
    /// The commit of each local branch, by short name; `nil` when git could not list the refs.
    let localTips: [String: String]?
    /// Names the set of branches and remote branches read: two reads with one generation saw the same
    /// refs. `nil` when git could not list them.
    let generation: Int?

    /// The commit `revision` names: a local branch's tip, or the commit itself; `nil` for anything else.
    func commit(of revision: String) -> String? {
        if let tip = localTips?[revision] { return tip }
        return ParentHold.isCommit(revision) ? revision : nil
    }
}
