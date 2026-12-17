import DrakkarModel

/// What the title bar's branch says about its upstream.
package enum UpstreamText {
    /// The branch tooltip: the counts in words, or why there are none; under the branch name when the
    /// name is cut.
    ///
    /// - Returns: The line, `nil` on a detached HEAD or while `upstream` is `nil`, before the status
    ///   is first read.
    package static func branchHint(
        _ upstream: UpstreamState?,
        ahead: Int,
        behind: Int,
        branch: String?,
        keys: CommandKeys
    ) -> String? {
        guard let upstream else { return nil }
        switch upstream {
        case .unset:
            guard branch != nil else { return nil }
            return "Not on origin yet: \(NamedCommand.push.tip("Push…", keys: keys)) puts it there"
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
                let update = NamedCommand.update.tip("Update project", keys: keys)
                return "\(GitText.count(behind, "commit")) to pull from \(name): \(update)"
            case (false, false):
                return "Up to date with \(name)"
            }
        }
    }
}
