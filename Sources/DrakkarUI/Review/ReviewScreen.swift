import AppKit
import DrakkarModel
import DrakkarState

/// What Review asks of the rest of the window.
@MainActor
struct ReviewActions {
    /// Merge and Push of a workspace as the menu of the panel's last line lists them.
    var finishItems: (ReviewStore, WorkspaceModel) -> (merge: MenuItem, push: MenuItem)
    /// Opens Delete of a workspace, of one repository or of several.
    var delete: (WorkspaceModel) -> Void
    /// Opens a file of a copy in an editor tab, at a one-based line when given.
    var openFile: (URL, Int?) -> Void
    /// What lives on which machine, and which of them do not answer; `nil` without servers.
    var machines: () -> MachineMarks? = { nil }
    /// The project's files, whose language servers the diff's ⌘-hover link and Go to definition ask; made
    /// the first time they are asked for.
    var files: () -> FilesStore? = { nil }
}

/// The parts of one project's Review on screen: the Changes panel and the tabs of diffs, which hand the keyboard and
/// the keys to each other.
@MainActor
final class ReviewScreen {
    // swiftlint:disable:previous ui_logic_whole_store - hands the project to the views it holds together
    let store: ReviewStore
    private(set) weak var project: ProjectStore?
    let actions: ReviewActions
    /// CHANGED FILES in the Changes panel, once it is made.
    weak var fileList: ReviewFileList?
    /// The file clicked in CHANGED FILES: its draft takes the keyboard when it opens again.
    var clickedFile: String?
    /// The line of a definition in a changed file opened for it: the cursor goes there once the file shows.
    var pendingDefinition: (path: String, line: DiffLineID)?
    private let diffs = NSHashTable<ReviewDiffTabView>.weakObjects()

    init(store: ReviewStore, project: ProjectStore, actions: ReviewActions) {
        self.store = store
        self.project = project
        self.actions = actions
    }

    func add(_ diff: ReviewDiffTabView) {
        diffs.add(diff)
    }

    /// The diff in the tab in front; `nil` while another tab is.
    var diffInFront: ReviewDiffTabView? {
        diffs.allObjects.first(where: \.isShownInWindow)
    }

    var keymap: [String: String] {
        project?.windowApp?.settings.keymap ?? [:]
    }

    /// The place's server while it does not answer.
    var offline: OfflineMachine? {
        guard let project else { return nil }
        return actions.machines()?.offline(place: project.project.root.path)
    }
}
