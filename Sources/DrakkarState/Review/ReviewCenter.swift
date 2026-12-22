import DrakkarModel
import Foundation
import Observation

/// What Review asks of the windows: only the terminal views hold the agents' processes and type into them, and only
/// the window shows a review's dialogs.
@MainActor
package protocol ReviewCenterDelegate: AnyObject {
    /// Types `text` into the prompt of the terminal of `pane` and submits it; false when the pane has no terminal.
    func sendToAgent(_ text: String, in pane: PaneModel, of project: ProjectStore) -> Bool
    /// Makes the window of `project` show the dialogs and notices of its review before Review was opened.
    func present(_ project: ProjectStore)
    /// Ends the program in the terminal of `pane` and keeps its last screen, as when it exits by itself.
    func endAgent(in pane: PaneModel, of project: ProjectStore)
    /// What runs in front of the shells of `tabs`, so a Delete no dialog asked about leaves running programs alone.
    func foregrounds(in tabs: [TabModel]) -> [UUID: PaneForeground]
}

/// Review of every open project: one ``ReviewStore`` per project, and the way notes reach an agent.
@Observable
package final class ReviewCenter {
    @ObservationIgnored let services: ReviewServices
    /// The app the reviews belong to: their removals and merges reach its trash, stores and agents.
    @ObservationIgnored weak let app: (any ReviewApp)?
    /// Types into the agents' terminals and shows the reviews' dialogs.
    @ObservationIgnored package weak var delegate: (any ReviewCenterDelegate)?
    @ObservationIgnored private var stores: [ObjectIdentifier: ReviewStore] = [:]

    /// Creates the center with the services Review needs beyond the project's own, for the projects of `app`.
    package init(services: ReviewServices, app: AppStore?) {
        self.services = services
        self.app = app
    }

    /// The review of `project`, created on first use.
    package func store(for project: ProjectStore) -> ReviewStore {
        stores = stores.filter { $0.value.project != nil }
        if let store = stores[ObjectIdentifier(project)] { return store }
        let store = ReviewStore(project: project, center: self)
        stores[ObjectIdentifier(project)] = store
        return store
    }

    /// Drops the notes and drafts kept for the project at `root`, which Drakkar no longer lists.
    func forgetNotes(ofProject root: URL) {
        services.notes?.forget(project: PathKey.normalized(root))
    }

    /// The projects whose notes another client changed on the host: `nil` when any may have.
    func notesChanges() -> AsyncStream<String?>? {
        services.notes?.changes()
    }

    /// Reads again the notes of the project at the normalized `root`, or of every project for `nil`, after
    /// another client changed them on the host.
    func reloadNotes(ofProject root: String?) async {
        let reviews = stores.values.filter { store in
            guard let project = store.project else { return false }
            return root == nil || PathKey.normalized(project.project.root) == root
        }
        for review in reviews { await review.notebook.reloadNotes() }
    }

    /// Writes the notes and drafts waiting to be kept for the next launch, before the app quits.
    package func saveNotes() async {
        await services.notes?.flush()
    }

    /// The review of `project` with its notices shown in the project's window, for a merge an agent
    /// asked for: the user sees what it did as after a Merge in Review.
    func presentedStore(for project: ProjectStore) -> ReviewStore {
        delegate?.present(project)
        return store(for: project)
    }
}
