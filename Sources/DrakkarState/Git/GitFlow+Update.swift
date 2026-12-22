import DrakkarModel

extension GitFlow {
    /// Update project ⌥⌘T: fetches, then moves a branch with no commits of its own to its upstream at once, or opens
    /// the window to choose Merge or Rebase when both sides have commits, a commit of its own came before the
    /// fast-forward, or to say why Update cannot run.
    ///
    /// The fetch, and the update with no window, run in the corner of the status bar and end in a notice. Update in
    /// the window closes it at once, and the update runs the same way. While one runs ⌥⌘T does nothing.
    /// - Returns: The window's model once it is shown, `nil` when the update ran without it or nothing was shown.
    @discardableResult
    package func showUpdate(_ project: ProjectStore) async -> UpdateStore? {
        guard project.repository.isGit, !isBusy else { return nil }
        let store = UpdateStore(
            project: project,
            details: services(for: project).details,
            mode: actions.updateMode
        )
        if case .ran(let report) = await actions.start(store) {
            await finishUpdate(project, of: store, report: report)
            return nil
        }
        weak var shown: (any GitShownDialog)?
        let close = closing({ shown }, for: project)
        let dialog = GitDialog.update(
            store,
            onUpdate: { [weak self, weak project] in
                guard let self, let project else { return }
                // Started before the window closes: ⌥⌘T pressed before the update starts must not open another.
                let running = self.actions.run(store) { [weak self] report in
                    await self?.finishUpdate(project, of: store, report: report)
                }
                guard running != nil else { return }
                close()
            },
            onCancel: close
        )
        shown = present(dialog, for: project)
        guard shown != nil else { return nil }
        return store
    }

    /// Tells the outcome of an update, `report` or the failure ``UpdateStore/error`` says.
    private func finishUpdate(_ project: ProjectStore, of store: UpdateStore, report: GitActionReport?) async {
        let outcome: NoticeContent =
            if let report {
                .gitAction(report)
            } else {
                .message(
                    NoticeMessage(
                        .error,
                        title: "Update failed",
                        // A long refusal of git stands whole in red lines; its first line would repeat it.
                        detail: store.errorOutput.isEmpty ? store.error : nil,
                        alert: store.errorOutput.isEmpty ? nil : store.errorOutput.joined(separator: "\n")
                    )
                )
            }
        post(outcome, for: project)
        await log.reload()
    }

    // MARK: - All projects of a folder of several

    /// Update all projects ⌥⌘T: Update project in each repository, in the corner of the status bar while it runs, then
    /// a notice with a line per project.
    ///
    /// Branches with no commits of their own fast-forward at once; those with commits on both sides wait for one
    /// Update window that asks Merge or Rebase for all of them.
    package func updateAllProjects(_ root: ProjectStore) async {
        let details = services(for: root).details
        let report = await actions.updateAllProjects(of: root, details: details) { [weak self] in
            await self?.chooseMode(forDiverged: $0, of: root)
        }
        guard let report else { return }
        post(.projectsReport(report), for: root)
        await log.reload()
    }

    /// Asks in the Update window how to update the projects of `root` whose branch has diverged.
    ///
    /// - Returns: Merge or Rebase; `nil` on Cancel or with no window.
    private func chooseMode(forDiverged projects: [String], of root: ProjectStore) async -> UpdateMode? {
        guard let window else { return nil }
        let question = DivergedUpdate(projects: projects, mode: actions.updateMode)
        return await withCheckedContinuation { continuation in
            // Weak: the dialog holds the answer through its buttons.
            weak var shown: (any GitShownDialog)?
            let answer = DivergedAnswer(continuation) { [weak window, weak root] in
                guard let dialog = shown else { return }
                dialog.close()
                if let root { window?.dismissed(root) }
            }
            let dialog = GitDialog.updateAll(
                question,
                onUpdate: { answer.give(question.mode) },
                onCancel: { answer.give(nil) }
            )
            // Shown while Update all projects runs, which ``present(_:for:)`` refuses as busy.
            shown = window.show(dialog, for: root)
            if shown == nil { answer.give(nil) }
        }
    }
}

/// The one answer to the Update window of Update all projects: the first given counts, as its buttons and its
/// window's close may each give one.
final class DivergedAnswer {
    private var continuation: CheckedContinuation<UpdateMode?, Never>?
    private let onAnswer: () -> Void

    init(_ continuation: CheckedContinuation<UpdateMode?, Never>, onAnswer: @escaping () -> Void) {
        self.continuation = continuation
        self.onAnswer = onAnswer
    }

    func give(_ mode: UpdateMode?) {
        guard let continuation else { return }
        self.continuation = nil
        onAnswer()
        continuation.resume(returning: mode)
    }
}
