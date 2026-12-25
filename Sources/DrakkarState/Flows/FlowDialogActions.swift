import DrakkarModel
import Foundation

/// What the dialogs of Settings › Flows do once answered, and the changes of a whole flow.
///
/// Each takes its flow and group from the dialog, never from the page: by the time it is answered the page may show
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

    /// Deletes a group and its lines; a failure opens the group and shows why under its fields.
    @discardableResult
    package func deleteGroup(_ ref: FlowGroupRef) -> Task<Void, Never>? {
        let row = state.selection
        state.removeGroup(ref.group, in: ref.flow)
        guard flows.flow(ref.flow)?.group(ref.group) != nil else { return nil }
        let problemID = FlowProblem.groupLine(ref.group)
        return Task { [flows, state, flowsFolder] in
            do {
                try await flows.deleteGroup(ref.group, in: ref.flow, keepLines: false)
                if state.problem?.line == problemID { state.problem = nil }
            } catch {
                Self.log.error("Group delete failed", error: error)
                // Re-check after await: the page may show another flow, with a group of the same id.
                guard (state.flow ?? flows.defaultFlow?.slug) == ref.flow else { return }
                state.removedGroups.remove(ref)
                if state.openGroup != ref.group {
                    let agent = row?.group == ref.group ? row?.agent : nil
                    state.show(.group(ref.group, in: agent), in: ref.flow)
                }
                state.problem = FlowsPage.problem(error, action: "delete", line: problemID, flowsFolder: flowsFolder)
            }
        }
    }

    // MARK: - Export and Import

    /// Writes flow `slug` as a folder of its own inside `folder`, then shows it with `reveal`; what stayed out of it is
    /// told under the page's head.
    @discardableResult
    package func exportFlow(_ slug: String, into folder: URL, reveal: @escaping (URL) -> Void) -> Task<Void, Never> {
        performFlowChange("export", noteIn: slug) { [flows, state] in
            let exported = try await flows.exportFlow(slug, into: folder)
            state.flowNote = Self.note(leftOut: exported.leftOut, by: "Exported", of: slug)
            reveal(exported.folder)
        }
    }

    /// Copies the flow in `folder` and shows it; what did not come along is told under the page's head.
    ///
    /// - Parameters:
    ///   - folder: The flow's folder.
    ///   - shown: The flow that shows, which a failure is told under.
    /// - Returns: The work, done once the flow is in.
    @discardableResult
    package func importFlow(from folder: URL, shown: String?) -> Task<Void, Never> {
        performFlowChange("import", noteIn: shown) { [flows, state] in
            let imported = try await flows.importFlow(from: folder)
            state.forgetRemoved(in: imported.slug)
            if let flow = flows.flow(imported.slug) { state.showFlow(flow, flows: flows) }
            state.flowNote = Self.note(leftOut: imported.leftOut, by: "Imported", of: imported.slug)
        }
    }

    private static func note(leftOut: [String], by action: String, of slug: String) -> FlowsPageState.FlowNote? {
        guard !leftOut.isEmpty else { return nil }
        let text = "\(action) without \(leftOut.joined(separator: ", "))"
        return .init(flow: slug, text: text, isProblem: false)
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
                if let note = state.flowNote, note.flow == slug, note.isProblem { state.flowNote = nil }
            } catch {
                Self.log.error("Flow \(action) failed", error: error)
                guard let slug else { return }
                state.flowNote = .init(
                    flow: slug,
                    text: FlowsPage.failure(error, action: action),
                    isProblem: true
                )
            }
        }
    }
}
