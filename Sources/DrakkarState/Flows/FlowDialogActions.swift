import DrakkarModel
import Foundation

/// What the dialogs of Settings › Flows do once answered, and the changes of a whole flow.
///
/// Each takes its flow and set from the dialog, never from the page: by the time it is answered the page may show
/// another flow. Each change returns its work, done once it is made; `nil` when nothing starts.
package struct FlowDialogActions {
    private static let log = DrakkarLog(.flows)

    package let flows: FlowsStore
    package let state: FlowsPageState
    /// The `flows/` folder, named by a failure to write in it.
    package let flowsFolder: URL?

    package init(flows: FlowsStore, state: FlowsPageState, flowsFolder: URL?) {
        self.flows = flows
        self.state = state
        self.flowsFolder = flowsFolder
    }

    /// Renames flow `slug` to the name typed in Rename flow; an empty or unchanged name does nothing.
    @discardableResult
    package func renameFlow(_ slug: String) -> Task<Void, Never>? {
        guard let flow = flows.flow(slug) else { return nil }
        let name = state.newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != flow.name else { return nil }
        return performFlowChange("rename", noteIn: slug) { [flows] in try await flows.renameFlow(slug, to: name) }
    }

    /// Deletes flow `slug`; the default flow stays.
    @discardableResult
    package func deleteFlow(_ slug: String) -> Task<Void, Never>? {
        guard slug != flows.defaultFlow?.slug else { return nil }
        return performFlowChange("delete", noteIn: slug) { [flows, state] in
            try await flows.deleteFlow(slug)
            // Re-check after await: the page may have moved on to another flow.
            guard state.flow == slug else { return }
            state.flow = nil
            state.select(nil)
        }
    }

    /// Deletes a set and its lines; a failure opens the set and shows why under its fields.
    @discardableResult
    package func deleteSet(_ ref: FlowSetRef) -> Task<Void, Never>? {
        state.removeSet(ref.set, in: ref.flow)
        guard flows.flow(ref.flow)?.group(ref.set) != nil else { return nil }
        let problemID = FlowProblem.setLine(ref.set)
        return Task { [flows, state, flowsFolder] in
            do {
                try await flows.deleteGroup(ref.set, in: ref.flow, keepLines: false)
                if state.problem?.line == problemID { state.problem = nil }
            } catch {
                Self.log.error("Set delete failed", error: error)
                // Re-check after await: the page may show another flow, with a set of the same id.
                guard (state.flow ?? flows.defaultFlow?.slug) == ref.flow else { return }
                if state.openSet != ref.set { state.show(.set(ref.set), in: ref.flow) }
                state.problem = FlowsPage.problem(error, action: "delete", line: problemID, flowsFolder: flowsFolder)
            }
        }
    }

    /// Runs a change of a whole flow; a failure says why in the note line under the head of flow
    /// `slug`.
    ///
    /// With no flow shown (`slug` is nil) there is no head to carry the note, so a failure is only
    /// logged; New flow still has to work then, as it is the way out of an empty list.
    @discardableResult
    package func performFlowChange(
        _ action: String,
        noteIn slug: String?,
        _ work: @escaping () async throws -> Void
    ) -> Task<Void, Never> {
        Task {
            do {
                try await work()
                if let note = state.importNote, note.flow == slug, note.isProblem { state.importNote = nil }
            } catch {
                Self.log.error("Flow \(action) failed", error: error)
                guard let slug else { return }
                state.importNote = .init(
                    flow: slug,
                    text: FlowsPage.failure(error, action: action),
                    isProblem: true
                )
            }
        }
    }
}
