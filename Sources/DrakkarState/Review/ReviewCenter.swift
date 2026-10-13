import DrakkarCore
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
}
