import DrakkarState

extension GitFeature {
    /// Shows the outcome of a rename at the bottom right of the project's window: `Renamed to feature/b`, yellow
    /// with Retry on origin when origin refused.
    func report(_ result: BranchRenameResult, for project: ProjectStore) {
        post(.branchRenamed(result), category: .gitReview, for: project)
    }

    /// Retry on origin on the notice of a renamed branch: does again what origin refused and tells how it went;
    /// a Retry that does nothing says why in a red notice.
    func retryBranchRename(_ retry: BranchRenameRetry, in project: ProjectStore) {
        let log = log(of: project)
        Task { [weak self, weak project] in
            do throws(BranchRenameError) {
                let result = try await log.retryRenameOnOrigin(retry)
                guard let self, let project else { return }
                self.report(result, for: project)
            } catch {
                guard let self, let project else { return }
                let message = NoticeMessage(
                    .error,
                    title: "Not renamed on origin",
                    detail: error.message,
                    alert: error.output.isEmpty ? nil : error.output.joined(separator: "\n")
                )
                self.post(.message(message), category: .gitReview, for: project)
            }
        }
    }
}
