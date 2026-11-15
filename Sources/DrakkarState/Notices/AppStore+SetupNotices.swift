import Foundation

/// A workspace's setup that failed, told as an agent's finish is: the command, its exit and the last line it printed,
/// with Show setup and Retry.
extension AppStore {
    /// Tells the user that the setup of the workspace at `path` of `project` failed; the notice of a tab the user
    /// looks at, whose strip says it, goes only to the history.
    ///
    /// - Parameters:
    ///   - failure: How it failed, as the workspace's Setup failed strip shows it.
    ///   - path: The workspace.
    ///   - project: The store whose workspace it is.
    func tellSetupFailed(_ failure: SetupFailure, at path: URL, in project: ProjectStore) {
        guard let workspace = project.workspace(at: path), let tab = project.tabs(for: workspace).first else { return }
        let notice = SetupFailedNotice(
            workspace: workspace.name,
            path: path,
            command: ProjectStore.firstCommand(of: project.workspaceSettings().setup),
            code: failure.code,
            error: SetupFailedNotice.lastLine(of: failure.output)
        )
        noticeCenter.post(
            .setupFailed(notice),
            category: .finished,
            from: project.noticeSource(of: tab),
            in: noticeWindow(for: project),
            seen: isVisible(tab, in: project)
        )
    }

    /// The store whose workspace's Setup failed strip `notice` tells, while the strip says it; `nil` once it went.
    package func store(failedSetupOf notice: SetupFailedNotice) -> ProjectStore? {
        projects.flatMap(\.placeGroup).first { project in
            if case .failed = project.setupStatus(at: notice.path) { true } else { false }
        }
    }

    /// Whether Retry of `notice` still runs the setup again: its workspace's strip still says Setup failed, and no
    /// run of it goes on.
    func canRetry(_ notice: SetupFailedNotice) -> Bool {
        guard case .failed(let failure)? = store(failedSetupOf: notice)?.setupStatus(at: notice.path) else {
            return false
        }
        return !failure.isRunning
    }
}
