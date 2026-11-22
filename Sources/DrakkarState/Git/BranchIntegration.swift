import DrakkarModel
import Foundation

/// Merge '<branch>' into '<current>' and Rebase '<current>' onto '<branch>' of a branch's menu: the branch of the
/// main checkout takes the other one in.
package enum BranchIntegration {
    /// What the window tells once it ran.
    package enum Outcome: Sendable, Hashable {
        /// It went through, or there was nothing to take in: the notice to show.
        case done(GitActionReport)
        /// git stopped and waits in the main checkout; the bar of the Git log and Commit finish it.
        case stopped(GitOperation)
        /// Nothing changed: `Merge failed` with git's lines.
        case failed(NoticeMessage)
    }

    /// Merges `branch` into the branch of the main checkout, or rebases that branch onto it.
    ///
    /// - Parameters:
    ///   - mode: Merge or rebase.
    ///   - branch: The branch to take in, as the menu names it: `feature/login`, `origin/main`.
    ///   - project: The repository, whose main checkout changes.
    ///   - details: Counts the files a merge brought.
    /// - Returns: The outcome to tell; the project's git state is read again before it returns.
    package static func run(_ mode: PullMode, _ branch: String, in project: ProjectStore, details: any GitDetails)
        async -> Outcome
    {
        let root = project.project.root
        let git = project.services.git
        let current = project.main.branch ?? "HEAD"
        let merges = mode == .merge
        do {
            let before = try await git.revision("HEAD", in: root)
            // What comes in for a merge, what is replayed for a rebase.
            let commits = try await git.commitCount(merges ? "HEAD..\(branch)" : "\(branch)..HEAD", in: root)
            let outcome = try await git.integrate(mode, branch, in: root)
            await project.refreshGit()
            switch outcome {
            case .upToDate:
                let detail = merges ? "It already has everything of \(branch)" : "It is already on top of \(branch)"
                return .done(GitActionReport(title: "\(current) is up to date", detail: detail))
            case .stopped(let operation):
                return .stopped(operation)
            case .done(let restore):
                let title = merges ? "Merged \(branch) into \(current)" : "Rebased \(current) onto \(branch)"
                if case .keptInStash(let stash) = restore {
                    return .done(.keptInStash(stash, done: title, by: merges ? "the merge" : "the rebase"))
                }
                let detail: String
                if merges {
                    var counts = [GitText.count(commits, "commit")]
                    // The merge is done: a count that fails only leaves the files out.
                    if let before, let files = try? await details.numstat(from: before, to: "HEAD", in: root) {
                        counts.append(GitText.count(files.count, "file"))
                    }
                    detail = counts.joined(separator: ", ")
                } else {
                    detail = "\(GitText.count(commits, "commit")) replayed"
                }
                return .done(GitActionReport(title: title, detail: detail, showsCommits: true))
            }
        } catch {
            await project.refreshGit()
            let lines = ProjectStore.longFailure(of: error)?.lines ?? []
            return .failed(
                NoticeMessage(
                    .error,
                    title: merges ? "Merge failed" : "Rebase failed",
                    // A long refusal of git stands whole in red lines; its first line would repeat it.
                    detail: lines.isEmpty ? ProjectStore.message(of: error) : nil,
                    alert: lines.isEmpty ? nil : lines.joined(separator: "\n")
                )
            )
        }
    }
}
