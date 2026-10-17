import DrakkarCore

/// What the title bar's branch says about its upstream, as `BranchActions.dc.html` writes it in the
/// block "↑ and ↓".
package enum UpstreamText {
    /// The second line of the branch tooltip: the counts in words, or why there are none.
    ///
    /// - Returns: The line, `nil` on a detached HEAD or while `upstream` is `nil`, before the status
    ///   is first read.
    package static func branchHint(_ upstream: UpstreamState?, ahead: Int, behind: Int, branch: String?) -> String? {
        guard let upstream else { return nil }
        switch upstream {
        case .unset:
            return branch == nil ? nil : "Not on origin yet: Push… (⇧⌘K) puts it there"
        case .gone(let name):
            let remote = name.split(separator: "/", maxSplits: 1).first.map(String.init) ?? name
            return "\(name) is gone from \(remote)"
        case .tracking(let name):
            switch (ahead > 0, behind > 0) {
            case (true, true):
                return "\(GitText.count(ahead, "commit")) to push to \(name), \(behind) to pull from it"
            case (true, false):
                return "\(GitText.count(ahead, "commit")) to push to \(name)"
            case (false, true):
                return "\(GitText.count(behind, "commit")) to pull from \(name): Update project (⌥⌘T)"
            case (false, false):
                return "Up to date with \(name)"
            }
        }
    }
}
