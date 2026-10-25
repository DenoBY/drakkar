import DrakkarCore
import Foundation

/// What the Workspace settings card shows and the user typed, kept in step with the settings on disk.
///
/// When `.drakkar/workspace.json` appears or changes while edits wait in the card, they are not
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
    package var list: WorkspaceCopyList { WorkspaceCopyList(rows: rows, removedPresets: removedPresets) }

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
        } else if SyncPreset.named(path) != nil {
            rows.append(CopyRow(path: WorkspaceCopyList.normalizedPath(path), mode: mode))
            removedPresets.removeAll { $0 == WorkspaceCopyList.normalizedPath(path) }
        }
    }

    /// Takes the line `path` out of the list; a preset is remembered as removed, so it is not synced on its own.
    package mutating func removeRow(_ path: String) {
        if let index = index(of: path) { rows.remove(at: index) }
        if let preset = SyncPreset.named(path), !removedPresets.contains(preset.path) {
            removedPresets.append(preset.path)
        }
    }

    /// Adds the line `path` with `mode` at the end, unless the list has it; a removed preset is no
    /// longer removed.
    package mutating func addRow(_ path: String, mode: CopyMode) {
        if let preset = SyncPreset.named(path) { removedPresets.removeAll { $0 == preset.path } }
        guard index(of: path) == nil else { return }
        rows.append(CopyRow(path: mode == .sync ? WorkspaceCopyList.normalizedPath(path) : path, mode: mode))
    }

    /// The index of the line `path`: the same pattern, or the same path once normalized for a synced line
    /// or a preset.
    private func index(of path: String) -> Int? {
        let normalized = WorkspaceCopyList.normalizedPath(path)
        return rows.firstIndex { row in
            row.path == path
                || ((row.mode == .sync || SyncPreset.named(row.path) != nil)
                    && WorkspaceCopyList.normalizedPath(row.path) == normalized)
        }
    }

    /// True when the repository's file took over while edits waited: they cannot be saved.
    package var isOverridden: Bool { fileTookOver != nil }

    /// True when the settings come from `.drakkar/workspace.json` and are read-only here.
    package var isFromRepository: Bool { snapshot.source == .repoFile }

    /// True when a field differs from the settings last read.
    package var isEdited: Bool {
        areCommandsEdited || list != snapshot.copyList
    }

    /// True when setup, full setup or teardown differs from the settings last read: Done makes the edited
    /// one the user's own, so Allow would approve commands no longer shown.
    package var areCommandsEdited: Bool {
        setup != (snapshot.setup ?? "") || fullSetup != (snapshot.fullSetup ?? "")
            || teardown != (snapshot.teardown ?? "")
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
