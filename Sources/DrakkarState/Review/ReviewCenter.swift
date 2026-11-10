import DrakkarModel
import Foundation
import Observation

/// Review of every open project: one ``ReviewStore`` per project, and the way notes reach an agent.
@Observable
package final class ReviewCenter {
    @ObservationIgnored let services: ReviewServices
    /// Types text into the prompt of an agent's terminal and submits it; false when the pane has no terminal.
    ///
    /// The UI fills it: only the terminal views can type into the agent.
    @ObservationIgnored package var sendToAgent: ((ProjectStore, PaneModel, String) -> Bool)?
    /// Makes the project's window show the dialogs and notices of its review before Review was opened.
    ///
    /// The UI fills it: only the window can show them.
    @ObservationIgnored package var present: ((ProjectStore) -> Void)?
    /// Ends the program in an agent's terminal and keeps its last screen, as when it exits by itself.
    ///
    /// The UI fills it: only the terminal views hold the process.
    @ObservationIgnored package var endAgent: ((ProjectStore, PaneModel) -> Void)?
    /// What runs in front of the shells of the given tabs, so a Delete no dialog asked about leaves
    /// running programs alone.
    ///
    /// The UI fills it: only the terminal views know.
    @ObservationIgnored package var foregrounds: (([TabModel]) -> [UUID: PaneForeground])?
    @ObservationIgnored private var stores: [ObjectIdentifier: ReviewStore] = [:]

    /// Creates the center with the services Review needs beyond the project's own.
    package init(services: ReviewServices) {
        self.services = services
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
        for review in reviews { await review.reloadNotes() }
    }

    /// Writes the notes and drafts waiting to be kept for the next launch, before the app quits.
    package func saveNotes() async {
        await services.notes?.flush()
    }

    /// The review of `project` with its notices shown in the project's window, for a merge an agent
    /// asked for: the user sees what it did as after a Merge in Review.
    func presentedStore(for project: ProjectStore) -> ReviewStore {
        present?(project)
        return store(for: project)
    }
}
