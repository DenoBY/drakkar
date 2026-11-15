import DrakkarModel
import Foundation

/// What the Workspace settings card shows and the user typed, kept in step with the settings on disk.
///
/// When `.drakkar/workspace/workspace.json` appears or changes while edits wait in the card, they are not
/// saved: the file sets the fields now. The edits stay in view until Reload shows the file.
package struct WorkspaceSettingsDraft: Sendable, Hashable {
    /// The settings the card shows, as last read; the edits are compared with them.
    package private(set) var snapshot: WorkspaceSettingsSnapshot
    package var setup: String
    package var fullSetup: String
    package var teardown: String
    /// The lines of the copy list with their modes, in the order they were read or added.
    ///
    /// A preset synced without a line (``WorkspaceCopyList/implicitPresets``) is not among them until the
    /// user changes its mode.
    package private(set) var rows: [CopyRow]
    /// The presets the user removed.
    package private(set) var removedPresets: [String]
    /// The settings of the repository's file that took over while edits waited; Reload shows them.
    package private(set) var fileTookOver: WorkspaceSettingsSnapshot?

    package init(_ snapshot: WorkspaceSettingsSnapshot) {
        self.snapshot = snapshot
        setup = snapshot.setup ?? ""
        fullSetup = snapshot.fullSetup ?? ""
        teardown = snapshot.teardown ?? ""
        rows = snapshot.copyList.rows
        removedPresets = snapshot.removedPresets
    }

    /// The copy list as edited, what Done saves
    /// (``ProjectStore/saveWorkspaceSettings(setup:fullSetup:teardown:list:shown:)``).
    package var list: WorkspaceCopyList {
        WorkspaceCopyList(rows: rows, removedPresets: removedPresets, presets: snapshot.presets)
    }

    /// The copied lines as edited.
    package var copy: [String] { list.copied }

    /// The line for `path` as shown: a line, else a preset synced without one; `nil` for neither.
    package func row(_ path: String) -> CopyRow? {
        if let index = index(of: path) { return rows[index] }
        return list.implicitPresets.contains { $0.path == WorkspaceCopyList.normalizedPath(path) }
            ? CopyRow(path: WorkspaceCopyList.normalizedPath(path), mode: .sync) : nil
    }

    /// Gives the line `path` the mode `mode`; a preset synced without a line becomes a line.
    ///
    /// Whether the line may be synced (one path git ignores) is the caller's to check
    /// (``CopyListFacts/canSync(_:)``).
    package mutating func setMode(_ mode: CopyMode, of path: String) {
        if let index = index(of: path) {
            rows[index] = CopyRow(path: mode == .sync ? WorkspaceCopyList.normalizedPath(path) : path, mode: mode)
        } else if preset(named: path) != nil {
            rows.append(CopyRow(path: WorkspaceCopyList.normalizedPath(path), mode: mode))
            removedPresets.removeAll { $0 == WorkspaceCopyList.normalizedPath(path) }
        }
    }

    /// Takes the line `path` out of the list; a preset is remembered as removed, so it is not synced on its own.
    package mutating func removeRow(_ path: String) {
        if let index = index(of: path) { rows.remove(at: index) }
        if let preset = preset(named: path), !removedPresets.contains(preset.path) {
            removedPresets.append(preset.path)
        }
    }

    /// Adds the line `path` with `mode` at the end, unless the list has it; a removed preset is no
    /// longer removed.
    package mutating func addRow(_ path: String, mode: CopyMode) {
        if let preset = preset(named: path) { removedPresets.removeAll { $0 == preset.path } }
        guard index(of: path) == nil else { return }
        rows.append(CopyRow(path: mode == .sync ? WorkspaceCopyList.normalizedPath(path) : path, mode: mode))
    }

    /// The index of the line `path`: the same pattern, or the same path once normalized for a synced line
    /// or a preset.
    private func index(of path: String) -> Int? {
        let normalized = WorkspaceCopyList.normalizedPath(path)
        return rows.firstIndex { row in
            row.path == path
                || ((row.mode == .sync || preset(named: row.path) != nil)
                    && WorkspaceCopyList.normalizedPath(row.path) == normalized)
        }
    }

    /// The preset a line names, such as `.claude` for `/.claude/`; `nil` for any other line.
    private func preset(named line: String) -> SyncPreset? {
        let path = WorkspaceCopyList.normalizedPath(line)
        return snapshot.presets.first { $0.path == path }
    }

    /// True when the repository's file took over while edits waited: they cannot be saved.
    package var isOverridden: Bool { fileTookOver != nil }

    /// True when the settings come from `.drakkar/workspace/workspace.json` and are read-only here.
    package var isFromRepository: Bool { snapshot.source == .repoFile }

    /// True when the copy list differs from the settings last read.
    package var isCopyListEdited: Bool {
        list != snapshot.copyList
    }

    /// Takes the copy list as `other` holds it: the same list edited for the project on another machine.
    package mutating func takeCopyList(of other: WorkspaceSettingsDraft) {
        rows = other.rows
        removedPresets = other.removedPresets
    }

    /// True when a field differs from the settings last read.
    package var isEdited: Bool {
        areCommandsEdited || isCopyListEdited
    }

    /// True when setup, full setup or teardown differs from the settings last read: Done makes the edited
    /// one the user's own.
    package var areCommandsEdited: Bool {
        setup != (snapshot.setup ?? "") || fullSetup != (snapshot.fullSetup ?? "")
            || teardown != (snapshot.teardown ?? "")
    }

    /// The text of each command waiting for Allow that the user changed, by command: what the Allow box
    /// shows and saves in place of the waiting one.
    ///
    /// A change of blanks around the text is none, as for Done; none while the repository's file took over.
    package var editedWaitingCommands: [PendingWorkspaceCommands.Command: String] {
        guard let pending = snapshot.pending, !isOverridden else { return [:] }
        var edited: [PendingWorkspaceCommands.Command: String] = [:]
        for command in pending.waiting {
            let text = self[command]
            let shown = command.pick(setup: snapshot.setup, teardown: snapshot.teardown, fullSetup: snapshot.fullSetup)
            if WorkspaceConfig.normalizedCommand(text) != WorkspaceConfig.normalizedCommand(shown) {
                edited[command] = text
            }
        }
        return edited
    }

    /// Takes the settings read after Allow saved `saved`, the edits it was given.
    ///
    /// They are no longer edits, so Done does not save them again and Cancel keeps them. A field typed over
    /// since keeps its new text.
    package mutating func allowSaved(
        _ saved: [PendingWorkspaceCommands.Command: String],
        fresh: WorkspaceSettingsSnapshot
    ) {
        let kept = saved.filter { command, text in
            self[command] == text
                && WorkspaceConfig.normalizedCommand(text)
                    == WorkspaceConfig.normalizedCommand(
                        command.pick(setup: fresh.setup, teardown: fresh.teardown, fullSetup: fresh.fullSetup)
                    )
        }
        diskChanged(to: fresh)
        guard fileTookOver == nil else { return }
        for command in kept.keys {
            self[command] = command.pick(setup: fresh.setup, teardown: fresh.teardown, fullSetup: fresh.fullSetup) ?? ""
        }
    }

    /// The field of `command`.
    private subscript(command: PendingWorkspaceCommands.Command) -> String {
        get { command.pick(setup: setup, teardown: teardown, fullSetup: fullSetup) }
        set {
            switch command {
            case .setup: setup = newValue
            case .teardown: teardown = newValue
            case .fullSetup: fullSetup = newValue
            }
        }
    }

    /// Takes the settings read again after a change on disk.
    ///
    /// Without edits the card shows them. A field the user changed keeps what they typed while it
    /// can still be saved here; once the repository's file supplies the settings, edits are not
    /// dropped unseen: the card keeps them and waits for Reload. A file gone again before Reload
    /// lets them be saved after all.
    ///
    /// - Returns: True when anything the card shows changed.
    @discardableResult
    package mutating func diskChanged(to fresh: WorkspaceSettingsSnapshot) -> Bool {
        if fileTookOver != nil {
            guard fresh.source == .repoFile else {
                fileTookOver = nil
                take(fresh)
                return true
            }
            guard fresh != fileTookOver else { return false }
            fileTookOver = fresh
            return true
        }
        guard fresh != snapshot else { return false }
        if isEdited, !isFromRepository, fresh.source == .repoFile {
            fileTookOver = fresh
            return true
        }
        take(fresh)
        return true
    }

    /// Reload: drops the edits and shows the settings of the repository's file.
    package mutating func reloadFromFile() {
        guard let file = fileTookOver else { return }
        fileTookOver = nil
        snapshot = file
        setup = file.setup ?? ""
        fullSetup = file.fullSetup ?? ""
        teardown = file.teardown ?? ""
        rows = file.copyList.rows
        removedPresets = file.removedPresets
    }

    /// Shows `fresh`, keeping the fields the user changed while they can be saved here.
    private mutating func take(_ fresh: WorkspaceSettingsSnapshot) {
        let old = snapshot
        snapshot = fresh
        let readOnly = fresh.source == .repoFile
        if readOnly || setup == (old.setup ?? "") { setup = fresh.setup ?? "" }
        if readOnly || fullSetup == (old.fullSetup ?? "") { fullSetup = fresh.fullSetup ?? "" }
        if readOnly || teardown == (old.teardown ?? "") { teardown = fresh.teardown ?? "" }
        if readOnly || fresh.copyFromRepository || list == old.copyList {
            rows = fresh.copyList.rows
            removedPresets = fresh.removedPresets
        }
    }
}
