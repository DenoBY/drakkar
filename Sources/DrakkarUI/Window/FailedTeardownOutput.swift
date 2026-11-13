import AppKit
import DrakkarModel
import DrakkarState

/// Show full output of a teardown that failed at the purge, from its notice or from Workspace settings.
enum FailedTeardownOutput {
    /// The tooltip of Erase anyway.
    static let eraseHint = "Erases the folder without teardown; what it cleans up stays"

    /// Shows what the failed teardown of `entry` printed, `Teardown output` with the workspace's name.
    static func show(_ entry: TrashedWorktree, in window: NSWindow) {
        RunSetupDialog.output(
            entry.failedTeardown?.output ?? "",
            title: "Teardown output",
            emptyText: "The teardown printed nothing.",
            workspace: entry.workspaceName
        )
        .show(in: window)
    }
}
