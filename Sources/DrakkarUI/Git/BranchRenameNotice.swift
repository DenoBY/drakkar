import DrakkarState

extension GitFeature {
    /// Shows the outcome of a rename at the bottom right of the project's window: `Renamed to feature/b`, yellow
    /// with Retry on origin when origin refused.
    func report(_ result: BranchRenameResult, for project: ProjectStore) {
        post(.branchRenamed(result), category: .gitReview, for: project)
    }

    /// Retry on origin on the notice of a renamed branch: does again what origin refused and tells how it went;
    /// a Retry that does nothing says why in a red notice.
    ///
    /// - Returns: True once it told the outcome of the rename; false when the Retry did nothing.
    package func retryBranchRename(_ retry: BranchRenameRetry, in project: ProjectStore) async -> Bool {
        do throws(BranchRenameError) {
            let result = try await log(of: project).retryRenameOnOrigin(retry)
            report(result, for: project)
            return true
        } catch {
            let message = NoticeMessage(
                .error,
                title: "Not renamed on origin",
                detail: error.message,
                alert: error.output.isEmpty ? nil : error.output.joined(separator: "\n")
            )
            post(.message(message), category: .gitReview, for: project)
            return false
        }
    }
}
