import DrakkarModel
import Foundation

/// Cherry-pick of a commit's menu in the Git log: the commit applied onto the branch of the main checkout.
package enum CommitCherryPick {
    /// Applies `commit` onto the branch of the main checkout of `project`.
    ///
    /// - Parameters:
    ///   - commit: The full hash.
    ///   - project: The repository of the commit, whose main checkout changes.
    ///   - details: Counts the files the new commit changes.
    /// - Returns: What to tell, as Merge and Rebase of a branch's menu tell it; the project's git state is read
    ///   again before it returns.
    package static func run(_ commit: String, in project: ProjectStore, details: any GitDetails) async
        -> BranchIntegration.Outcome
    {
        let root = project.project.root
        let git = project.services.git
        let current = project.main.branch ?? "HEAD"
        let short = GitText.short(commit)
        do {
            let outcome = try await git.cherryPick(commit, in: root)
            await project.refreshGit()
            switch outcome {
            case .empty:
                let report = GitActionReport(
                    title: "Nothing to cherry-pick",
                    detail: "\(current) already has these changes"
                )
                return .done(report)
            case .stopped(let operation):
                return .stopped(operation)
            case .done(let head):
                // The pick is done: a count that fails only leaves the files out.
                let files = try? await details.numstat(from: "\(head)^", to: head, in: root)
                let report = GitActionReport(
                    title: "Cherry-picked \(short) into \(current)",
                    detail: files.map { GitText.count($0.count, "file") } ?? "",
                    showsCommits: true
                )
                return .done(report)
            }
        } catch {
            await project.refreshGit()
            let lines = ProjectStore.longFailure(of: error)?.lines ?? []
            return .failed(
                NoticeMessage(
                    .error,
                    title: "Cherry-pick failed",
                    // A long refusal of git stands whole in red lines; its first line would repeat it.
                    detail: lines.isEmpty ? ProjectStore.message(of: error) : nil,
                    alert: lines.isEmpty ? nil : lines.joined(separator: "\n")
                )
            )
        }
    }
}
