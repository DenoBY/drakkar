import DrakkarModel
import DrakkarServices
import Foundation

/// A save to `.drakkar/workspace/workspace.json`, where the project keeps its settings there.
extension WorkspaceSettingsToolBroker {
    /// Changes the copy list of `.drakkar/workspace/workspace.json`, only while it holds the bytes of `file`.
    ///
    /// Each line in `waiting` that was not already the user's own, or is widened, is named as the agent's in the
    /// preferences until the user allows it. The lines `waiting` asks to be shared wait in the preferences: the shared
    /// lines live in Drakkar whatever the machine's own list does.
    func saveToFile(
        _ arguments: WorkspaceSettingsArguments,
        waiting: Waiting,
        file: ReadFile,
        app: any WorkspaceSettingsToolApp,
        for caller: Caller
    ) async throws -> Saved {
        let asked = waiting.shared.asked
        let list = FileCopyList(arguments, in: file.config, agents: caller.project.services.agents)
        guard list.rewritesFile || !asked.isEmpty else {
            let marks = app.preferencesApp.preferences(for: caller.root).pendingLines
            return Saved(undo: nil, note: "", waiting: waiting.rows.filter { marks.contains($0.path) })
        }
        let edit = WorkspaceConfigEdit(copy: list.copy, sync: list.sync, removedPresets: list.presets)
        // Rewriting would change the file's format even with nothing to change in it.
        let writtenBytes =
            list.rewritesFile
            ? try await caller.project.settings.writeConfig(.replace(edit, expecting: file.bytes)) ?? Data()
            : file.bytes
        // Read after the await: the preferences may have changed meanwhile.
        let kept = app.preferencesApp.preferences(for: caller.root)
        let shared = Self.asking(asked, besides: kept.pendingSharedList, shared: kept.sharedCopyList)
        let pendingLinesWritten = list.marks(kept.pendingLines, waiting: waiting)
        caller.project.updatePreferences { entry in
            entry.pendingLines = pendingLinesWritten
            entry.pendingSharedList = shared
            entry.workspaceSetupAnswered = true
        }
        let marked = waiting.rows.filter { pendingLinesWritten.contains($0.path) }
        return Saved(
            undo: .file(
                previous: file.bytes,
                written: writtenBytes,
                pendingLinesBefore: kept.pendingLines,
                pendingLinesWritten: pendingLinesWritten,
                sharedBefore: kept.pendingSharedList,
                sharedWritten: shared
            ),
            // Only lines asked to be shared: the file is as it was, and the answer says what waits.
            note: list.rewritesFile ? Self.savedToFile(waits: !marked.isEmpty) : "",
            waiting: marked
        )
    }
}

private struct FileCopyList {
    private(set) var copy = WorkspaceConfigChange<[String]>.unchanged
    private(set) var sync = WorkspaceConfigChange<[String]>.unchanged
    private(set) var presets = WorkspaceConfigChange<[String]>.unchanged
    /// The lines before and after, for the marks of those waiting for Allow; `nil` when the agent sent no list.
    private var lists: (old: WorkspaceCopyList, new: WorkspaceCopyList)?

    init(_ arguments: WorkspaceSettingsArguments, in config: WorkspaceConfig, agents: AgentRegistry) {
        guard case .set(let copied) = arguments.copy else { return }
        let old = WorkspaceCopyList(
            stored: config.copy ?? [],
            sync: config.sync,
            removedPresets: config.removedPresets,
            agents: agents
        )
        let list = old.replacingLines(copied: copied, synced: arguments.synced)
        lists = (old, list)
        if list.copied != config.copy { copy = .set(list.copied) }
        if list.synced != config.sync { sync = .set(list.synced) }
        if list.removedPresets != (config.removedPresets ?? []) {
            presets = list.removedPresets.isEmpty ? .clear : .set(list.removedPresets)
        }
    }

    var rewritesFile: Bool { copy != .unchanged || sync != .unchanged || presets != .unchanged }

    func marks(_ marked: [String], waiting: WorkspaceSettingsToolBroker.Waiting) -> [String] {
        guard let lists else { return marked }
        return WorkspaceSettingsToolBroker.marks(
            marked,
            old: lists.old,
            saved: lists.new,
            waiting: waiting.rows,
            widened: waiting.widened
        )
    }
}
