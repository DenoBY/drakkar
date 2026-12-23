import DrakkarCore
import DrakkarServices
import Foundation
import Observation

/// What the panel sizes need from the app: a save of the state once a size changed.
@MainActor
protocol AppPanelsDelegate: AnyObject {
    func scheduleSave()
}

/// The sizes the user dragged the panels of the windows and the dialogs to, the same in every window and kept for the
/// next launch.
@Observable
package final class AppPanels {
    /// Width the user dragged the sidebar to, the same in every window; `nil` for the default.
    package private(set) var sidebarWidth: Double?
    /// Width the user dragged the Files panel to, `nil` for the default.
    package private(set) var filesPanelWidth: Double?
    /// Width the user dragged the Ask panel to, `nil` for the default.
    package private(set) var askPanelWidth: Double?
    /// Width the user dragged the Changes panel to while it is alone in the right column, `nil` for the default.
    package private(set) var changesPanelWidth: Double?
    /// Share of the right column's height the user dragged the Changes panel above Ask to; `nil` for the default.
    package private(set) var changesPanelShare: Double?
    /// Height the user dragged the Git log to, the same in every window; `nil` for the default.
    package private(set) var gitLogHeight: Double?
    /// Width the user dragged the Git log's branches column to, the same in every window; `nil` for the default.
    package private(set) var gitTreeWidth: Double?
    /// True while the user keeps the Git log's branches column hidden, the same in every window; showing it again
    /// brings back ``gitTreeWidth``.
    package private(set) var gitTreeHidden = false
    /// Width the user dragged the Git log's details column to, the same in every window; `nil` for the default.
    package private(set) var gitDetailsWidth: Double?
    /// Share of the Git log's details height the user dragged the commit's files to, the same in every window;
    /// `nil` for the default.
    package private(set) var gitCommitFilesShare: Double?
    /// Width the user dragged the Push dialog's commits column to, the same in every project; `nil` for the
    /// default, which grows with the dialog.
    package private(set) var pushCommitsWidth: Double?
    /// Width the user dragged the Session screen's PROMPTS column to, the same in every window; `nil` for the
    /// default.
    package private(set) var sessionPromptsWidth: Double?
    /// Sizes the user dragged resizable dialogs to, by dialog, the same in every project; a dialog not
    /// listed opens at its default size.
    package private(set) var dialogSizes: [String: DialogSize] = [:]
    /// Where the user left the Scratch window; `nil` for its default frame.
    package private(set) var scratchWindowFrame: ScratchWindowSavedFrame?
    /// The app, which saves the sizes.
    @ObservationIgnored weak var delegate: (any AppPanelsDelegate)?

    /// The sizes to save.
    var saved: PanelSizes {
        PanelSizes(
            sidebarWidth: sidebarWidth,
            filesPanelWidth: filesPanelWidth,
            askPanelWidth: askPanelWidth,
            changesPanelWidth: changesPanelWidth,
            changesPanelShare: changesPanelShare,
            gitLogHeight: gitLogHeight,
            gitTreeWidth: gitTreeWidth,
            gitTreeHidden: gitTreeHidden,
            gitDetailsWidth: gitDetailsWidth,
            gitCommitFilesShare: gitCommitFilesShare,
            pushCommitsWidth: pushCommitsWidth,
            sessionPromptsWidth: sessionPromptsWidth,
            dialogs: dialogSizes,
            scratchWindow: scratchWindowFrame
        )
    }

    /// Takes the sizes saved at the last launch.
    func restore(_ sizes: PanelSizes) {
        sidebarWidth = sizes.sidebarWidth
        filesPanelWidth = sizes.filesPanelWidth
        askPanelWidth = sizes.askPanelWidth
        changesPanelWidth = sizes.changesPanelWidth
        changesPanelShare = sizes.changesPanelShare
        gitLogHeight = sizes.gitLogHeight
        gitTreeWidth = sizes.gitTreeWidth
        gitTreeHidden = sizes.gitTreeHidden
        gitDetailsWidth = sizes.gitDetailsWidth
        gitCommitFilesShare = sizes.gitCommitFilesShare
        pushCommitsWidth = sizes.pushCommitsWidth
        sessionPromptsWidth = sizes.sessionPromptsWidth
        dialogSizes = sizes.dialogs
        scratchWindowFrame = sizes.scratchWindow
    }

    /// Keeps the sidebar width the user dragged to, for every window and the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeSidebar(to width: Double?) {
        guard sidebarWidth != width else { return }
        sidebarWidth = width
        delegate?.scheduleSave()
    }

    /// Keeps the Files panel width the user dragged to, for every window and the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeFilesPanel(to width: Double?) {
        guard filesPanelWidth != width else { return }
        filesPanelWidth = width
        delegate?.scheduleSave()
    }

    /// Keeps the Ask panel width the user dragged to, for every window and the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeAskPanel(to width: Double?) {
        guard askPanelWidth != width else { return }
        askPanelWidth = width
        delegate?.scheduleSave()
    }

    /// Keeps the width the user dragged the Changes panel to while it is alone in the right column.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeChangesPanel(to width: Double?) {
        guard changesPanelWidth != width else { return }
        changesPanelWidth = width
        delegate?.scheduleSave()
    }

    /// Keeps the share of the right column the user dragged the Changes panel above Ask to.
    ///
    /// - Parameter share: Share of the height, from 0 to 1; `nil` goes back to the default.
    package func shareRightColumn(_ share: Double?) {
        guard changesPanelShare != share else { return }
        changesPanelShare = share
        delegate?.scheduleSave()
    }

    /// Keeps the Git log height the user dragged to, for every window and the next launch.
    ///
    /// - Parameter height: Height in points, already within limits; `nil` goes back to the default.
    package func resizeGitLog(to height: Double?) {
        guard gitLogHeight != height else { return }
        gitLogHeight = height
        delegate?.scheduleSave()
    }

    /// Keeps where the user left the Scratch window and how large they made it, for the next time it shows and
    /// the next launch.
    ///
    /// - Parameter frame: The window's frame on the screens; `nil` goes back to the default frame.
    package func moveScratchWindow(to frame: ScratchWindowSavedFrame?) {
        guard scratchWindowFrame != frame else { return }
        scratchWindowFrame = frame
        delegate?.scheduleSave()
    }

    /// Keeps the width of the Git log's branches column, for every window and the next launch.
    package func resizeGitTree(to width: Double?) {
        guard gitTreeWidth != width else { return }
        gitTreeWidth = width
        delegate?.scheduleSave()
    }

    /// Hides or shows the Git log's branches column, for every window and the next launch; its width stays for
    /// when it shows again.
    package func hideGitTree(_ hidden: Bool) {
        guard gitTreeHidden != hidden else { return }
        gitTreeHidden = hidden
        delegate?.scheduleSave()
    }

    /// Keeps the width of the Git log's commit details column, for every window and the next launch.
    package func resizeGitDetails(to width: Double?) {
        guard gitDetailsWidth != width else { return }
        gitDetailsWidth = width
        delegate?.scheduleSave()
    }

    /// Keeps the share of the Git log's details height the commit's files take, for every window and the next
    /// launch.
    ///
    /// - Parameter share: From 0 to 1, already within limits; `nil` goes back to the default.
    package func resizeGitCommitFiles(to share: Double?) {
        guard gitCommitFilesShare != share else { return }
        gitCommitFilesShare = share
        delegate?.scheduleSave()
    }

    /// Keeps the width of the Push dialog's commits column, for every project and the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizePushCommits(to width: Double?) {
        guard pushCommitsWidth != width else { return }
        pushCommitsWidth = width
        delegate?.scheduleSave()
    }

    /// Keeps the width of the Session screen's PROMPTS column, for every window and the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeSessionPrompts(to width: Double?) {
        guard sessionPromptsWidth != width else { return }
        sessionPromptsWidth = width
        delegate?.scheduleSave()
    }

    /// Keeps the size a resizable dialog was dragged to, for every project and the next launch.
    ///
    /// - Parameters:
    ///   - dialog: The dialog's key, the same each time it opens, such as `commit`.
    ///   - size: Size in points, already within limits; `nil` goes back to the default.
    package func resizeDialog(_ dialog: String, to size: DialogSize?) {
        guard dialogSizes[dialog] != size else { return }
        dialogSizes[dialog] = size
        delegate?.scheduleSave()
    }
}

extension AppPanels: ProjectPanelsApp {}
