import DrakkarCore
import Foundation

/// What the Workspace settings card shows and the user typed, kept in step with the settings on disk.
///
/// When `.drakkar/workspace.json` appears or changes while edits wait in the card, they are not
/// saved: the file sets the fields now. The edits stay in view until Reload shows the file
/// (`Settings.dc.html`, "Workspace settings: файл изменился, пока правили").
package struct WorkspaceSettingsDraft: Sendable, Hashable {
    /// The settings the card shows, as last read; the edits are compared with them.
    package private(set) var snapshot: WorkspaceSettingsSnapshot
    package var setup: String
    package var teardown: String
    package var copy: [String]
    /// The settings of the repository's file that took over while edits waited; Reload shows them.
    package private(set) var fileTookOver: WorkspaceSettingsSnapshot?

    package init(_ snapshot: WorkspaceSettingsSnapshot) {
        self.snapshot = snapshot
        setup = snapshot.setup ?? ""
        teardown = snapshot.teardown ?? ""
        copy = snapshot.copy
    }

    /// True when the repository's file took over while edits waited: they cannot be saved.
    package var isOverridden: Bool { fileTookOver != nil }

    /// True when the settings come from `.drakkar/workspace.json` and are read-only here.
    package var isFromRepository: Bool { snapshot.source == .repoFile }

    /// True when a field differs from the settings last read.
    package var isEdited: Bool {
        areCommandsEdited || copy != snapshot.copy
    }

    /// True when setup or teardown differs from the settings last read: Done makes the edited one the
    /// user's own, so Allow would approve a pair no longer shown.
    package var areCommandsEdited: Bool {
        setup != (snapshot.setup ?? "") || teardown != (snapshot.teardown ?? "")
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
        teardown = file.teardown ?? ""
        copy = file.copy
    }

    /// Shows `fresh`, keeping the fields the user changed while they can be saved here.
    private mutating func take(_ fresh: WorkspaceSettingsSnapshot) {
        let old = snapshot
        snapshot = fresh
        let readOnly = fresh.source == .repoFile
        if readOnly || setup == (old.setup ?? "") { setup = fresh.setup ?? "" }
        if readOnly || teardown == (old.teardown ?? "") { teardown = fresh.teardown ?? "" }
        if readOnly || fresh.copyFromRepository || copy == old.copy { copy = fresh.copy }
    }
}
