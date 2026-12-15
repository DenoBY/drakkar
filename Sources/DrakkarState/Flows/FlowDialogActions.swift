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
        guard flows.flow(ref.flow)?.set(ref.set) != nil else { return nil }
        let problemID = FlowProblem.setLine(ref.set)
        return Task { [flows, state, flowsFolder] in
            do {
                try await flows.deleteSet(ref.set, in: ref.flow, keepLines: false)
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

    /// Clones the repository typed in Import from git into flow `slug`.
    @discardableResult
    package func importFromGit(into slug: String) -> Task<Void, Never>? {
        let source = state.gitSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return nil }
        state.importNote = .init(flow: slug, text: "Getting \(source)…", isProblem: false)
        return stagePlugin(in: slug) { [flows] in try await flows.stagePlugin(git: source) }
    }

    /// Asks Allow for the imported plugin `plugin` of flow `slug`.
    ///
    /// One with a link out of its copy never loads as it is: it is copied again with what the link
    /// leads to, and the question shows and Allow commits that copy, as for an import.
    /// - Returns: The copy; `nil` when the question shows at once.
    @discardableResult
    package func allowPlugin(_ plugin: ImportedFlowPlugin, in slug: String) -> Task<Void, Never>? {
        guard plugin.contents != plugin.contents.withoutLinkNotes else {
            state.ask(FlowPluginQuestion(flow: slug, plugin: plugin))
            return nil
        }
        return stagePlugin(in: slug) { [flows] in try await flows.stageCopy(of: plugin.slug) }
    }

    /// `Added <name>.` for a plugin flow `slug` does not have yet; `nil` for one it has, allowed again.
    private func addedNote(_ stage: FlowPluginStage, to slug: String) -> FlowsPageState.ImportNote? {
        let has = flows.flow(slug)?.lines.contains { $0.kind == .plugin(name: stage.slug) } ?? false
        return has ? nil : .init(flow: slug, text: "Added \(stage.contents.name).", isProblem: false)
    }

    /// Stages a plugin, then adds it to flow `slug`, or first asks Allow when it runs something.
    ///
    /// The question arrives after the copy is made, also when Settings shows another page or is
    /// closed by then; it waits as the dialog to show next.
    @discardableResult
    package func stagePlugin(in slug: String, _ work: @escaping () async throws -> FlowPluginStage) -> Task<Void, Never>
    {
        Task {
            do {
                let stage = try await work()
                if stage.contents.needsAllow {
                    state.importNote = nil
                    state.ask(FlowPluginQuestion(flow: slug, stage: stage))
                } else {
                    let note = addedNote(stage, to: slug)
                    try await flows.addPlugin(stage, to: slug, allowing: false)
                    state.importNote = note
                }
            } catch {
                Self.log.error("Flow import failed", error: error)
                state.importNote = .init(
                    flow: slug,
                    text: FlowsPage.importProblem(error, action: "import", dialect: flows.dialect),
                    isProblem: true
                )
            }
        }
    }

    /// The answer to the Allow question: add or allow, or drop the staged copy.
    @discardableResult
    package func answer(_ question: FlowPluginQuestion, allowing: Bool) -> Task<Void, Never> {
        Task {
            do {
                if let stage = question.stage {
                    guard allowing else {
                        await flows.discardPlugin(stage)
                        return
                    }
                    let note = addedNote(stage, to: question.flow)
                    try await flows.addPlugin(stage, to: question.flow, allowing: true)
                    state.importNote = note
                } else if let plugin = question.plugin, allowing {
                    try await flows.allowPlugin(plugin)
                }
            } catch {
                Self.log.error("Flow import failed", error: error)
                if let stage = question.stage { await flows.discardPlugin(stage) }
                state.importNote = .init(
                    flow: question.flow,
                    text: FlowsPage.importProblem(error, action: "import", dialect: flows.dialect),
                    isProblem: true
                )
            }
        }
    }

    /// Runs a change of a whole flow; a failure says why in the note line under the head of flow
    /// `slug`, as a failed export does.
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
                    text: FlowsPage.importProblem(error, action: action, dialect: flows.dialect),
                    isProblem: true
                )
            }
        }
    }
}
