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
    /// The lines of the machine's own list with their modes, in the order they were read or added.
    ///
    /// A preset synced without a line (``WorkspaceCopyList/implicitPresets``) is not among them until the
    /// user changes its mode.
    package private(set) var rows: [CopyRow]
    /// The presets the user removed from the machine's own list.
    package private(set) var removedPresets: [String]
    /// The lines every machine of the project keeps the same, in the order they were read or added.
    package private(set) var sharedRows: [CopyRow]
    /// The presets no machine syncs on its own (``SharedCopyList/removedPresets``).
    package private(set) var sharedRemoved: [String]
    /// True when `.drakkar/workspace/` stands with the shared lines.
    package private(set) var sharesDrakkarFolder: Bool
    /// The settings of the repository's file that took over while edits waited; Reload shows them.
    package private(set) var fileTookOver: WorkspaceSettingsSnapshot?

    package init(_ snapshot: WorkspaceSettingsSnapshot) {
        self.snapshot = snapshot
        setup = snapshot.setup ?? ""
        fullSetup = snapshot.fullSetup ?? ""
        teardown = snapshot.teardown ?? ""
        rows = snapshot.own.rows
        removedPresets = snapshot.own.removedPresets
        sharedRows = snapshot.shared.rows
        sharedRemoved = snapshot.shared.removedPresets
        sharesDrakkarFolder = snapshot.shared.drakkarFolder
    }

    /// The machine's own copy list as edited, what Done saves
    /// (``WorkspaceSettingsState/saveWorkspaceSettings(setup:fullSetup:teardown:list:shared:shown:)``).
    package var list: WorkspaceCopyList {
        WorkspaceCopyList(rows: rows, removedPresets: removedPresets, presets: snapshot.presets)
    }

    /// The lines every machine keeps the same, as edited.
    package var sharedList: SharedCopyList {
        SharedCopyList(rows: sharedRows, removedPresets: sharedRemoved, drakkarFolder: sharesDrakkarFolder)
    }

    /// The copy list new workspaces on the machine get: the shared lines and the own.
    package var joinedList: WorkspaceCopyList {
        sharedList.joined(with: list)
    }

    /// The copied lines as edited, shared and own.
    package var copy: [String] { joinedList.copied }

    /// The line for `path` as shown: a line of either list, else a preset synced without one; `nil` for neither.
    package func row(_ path: String) -> CopyRow? {
        if let index = Self.index(of: path, in: sharedRows, presets: snapshot.presets) { return sharedRows[index] }
        if let index = index(of: path) { return rows[index] }
        return joinedList.implicitPresets.contains { $0.path == WorkspaceCopyList.normalizedPath(path) }
            ? CopyRow(path: WorkspaceCopyList.normalizedPath(path), mode: .sync) : nil
    }

    /// True when `path` is a line every machine keeps the same.
    package func isShared(_ path: String) -> Bool {
        Self.index(of: path, in: sharedRows, presets: snapshot.presets) != nil
    }

    /// Gives the line `path` the mode `mode`, in the list that has it; a preset synced without a line becomes a line
    /// of the machine's own.
    ///
    /// Whether the line may be synced (one path git ignores) is the caller's to check
    /// (``CopyListFacts/canSync(_:)``).
    package mutating func setMode(_ mode: CopyMode, of path: String) {
        let line = CopyRow(path: mode == .sync ? WorkspaceCopyList.normalizedPath(path) : path, mode: mode)
        if let index = Self.index(of: path, in: sharedRows, presets: snapshot.presets) {
            sharedRows[index] = line
        } else if let index = index(of: path) {
            rows[index] = line
        } else if preset(named: path) != nil {
            rows.append(CopyRow(path: WorkspaceCopyList.normalizedPath(path), mode: mode))
            removedPresets.removeAll { $0 == WorkspaceCopyList.normalizedPath(path) }
        }
    }

    /// Takes the line `path` out of the list that has it; a preset is remembered as removed, so it is not synced on
    /// its own: on every machine for a shared one.
    package mutating func removeRow(_ path: String) {
        if let index = Self.index(of: path, in: sharedRows, presets: snapshot.presets) {
            sharedRows.remove(at: index)
            if let preset = preset(named: path), !sharedRemoved.contains(preset.path) {
                sharedRemoved.append(preset.path)
            }
            return
        }
        if let index = index(of: path) { rows.remove(at: index) }
        if let preset = preset(named: path), !removedPresets.contains(preset.path) {
            removedPresets.append(preset.path)
        }
    }

    /// Adds the line `path` with `mode` at the end of the machine's own list, or of the shared one, unless either
    /// has it; a removed preset is no longer removed.
    package mutating func addRow(_ path: String, mode: CopyMode, shared: Bool = false) {
        if let preset = preset(named: path) {
            removedPresets.removeAll { $0 == preset.path }
            sharedRemoved.removeAll { $0 == preset.path }
        }
        guard index(of: path) == nil, !isShared(path) else { return }
        let line = CopyRow(path: mode == .sync ? WorkspaceCopyList.normalizedPath(path) : path, mode: mode)
        if shared { sharedRows.append(line) } else { rows.append(line) }
    }

    /// Share with all machines: the line `path` of the machine's own list, or a preset synced without a line, goes
    /// to the end of the shared lines in its mode; `.drakkar/workspace/` for ``WorkspaceConfig/folderPath``.
    ///
    /// Another machine's line of the same name becomes this one there: its own list never holds a shared line.
    package mutating func share(_ path: String) {
        if WorkspaceConfig.namesDrakkarFolder(path) {
            sharesDrakkarFolder = true
            return
        }
        guard !isShared(path), let line = row(path) else { return }
        if let index = index(of: path) { rows.remove(at: index) }
        if let preset = preset(named: path) {
            sharedRemoved.removeAll { $0 == preset.path }
            removedPresets.removeAll { $0 == preset.path }
        }
        sharedRows.append(line)
    }

    /// Keep on this machine only: the shared line `path` goes to the end of the machine's own list in its mode, and
    /// the other machines stop copying it; `.drakkar/workspace/` for ``WorkspaceConfig/folderPath``.
    package mutating func keepOwn(_ path: String) {
        if WorkspaceConfig.namesDrakkarFolder(path) {
            sharesDrakkarFolder = false
            return
        }
        guard let index = Self.index(of: path, in: sharedRows, presets: snapshot.presets) else { return }
        let line = sharedRows.remove(at: index)
        // A preset no line names would be synced again on the other machines.
        if let preset = preset(named: path), !sharedRemoved.contains(preset.path) { sharedRemoved.append(preset.path) }
        removedPresets.removeAll { $0 == WorkspaceCopyList.normalizedPath(path) }
        if self.index(of: path) == nil { rows.append(line) }
    }

    /// The index of the line `path` of the machine's own list (``index(of:in:presets:)``).
    private func index(of path: String) -> Int? {
        Self.index(of: path, in: rows, presets: snapshot.presets)
    }

    /// The index of the line `path` in `rows`: the same pattern, or the same path once normalized for a synced line
    /// or a preset.
    private static func index(of path: String, in rows: [CopyRow], presets: [SyncPreset]) -> Int? {
        let normalized = WorkspaceCopyList.normalizedPath(path)
        return rows.firstIndex { row in
            row.path == path
                || ((row.mode == .sync || presets.contains { $0.path == WorkspaceCopyList.normalizedPath(row.path) })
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

    /// True when the machine's own list or the shared lines differ from the settings last read.
    package var isCopyListEdited: Bool {
        list != snapshot.own || isSharedListEdited
    }

    /// True when the shared lines differ from the settings last read.
    package var isSharedListEdited: Bool {
        sharedList != snapshot.shared
    }

    /// Takes the shared lines as `other` holds them: the same lines edited for the project on another machine, whose
    /// own list stays its own.
    ///
    /// A line of this machine's own list that is shared there becomes the shared one.
    package mutating func takeCopyList(of other: WorkspaceSettingsDraft) {
        sharedRows = other.sharedRows
        sharedRemoved = other.sharedRemoved
        sharesDrakkarFolder = other.sharesDrakkarFolder
        dropSharedFromOwn()
    }

    /// Takes the lines the shared list has out of the machine's own.
    private mutating func dropSharedFromOwn() {
        let shared = sharedRows
        let presets = snapshot.presets
        rows.removeAll { Self.index(of: $0.path, in: shared, presets: presets) != nil }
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
        rows = file.own.rows
        removedPresets = file.own.removedPresets
        sharedRows = file.shared.rows
        sharedRemoved = file.shared.removedPresets
        sharesDrakkarFolder = file.shared.drakkarFolder
    }

    /// Shows `fresh`, keeping the fields the user changed while they can be saved here.
    private mutating func take(_ fresh: WorkspaceSettingsSnapshot) {
        let old = snapshot
        snapshot = fresh
        let readOnly = fresh.source == .repoFile
        if readOnly || setup == (old.setup ?? "") { setup = fresh.setup ?? "" }
        if readOnly || fullSetup == (old.fullSetup ?? "") { fullSetup = fresh.fullSetup ?? "" }
        if readOnly || teardown == (old.teardown ?? "") { teardown = fresh.teardown ?? "" }
        if readOnly || fresh.copyFromRepository || list == old.own {
            rows = fresh.own.rows
            removedPresets = fresh.own.removedPresets
        }
        if sharedList == old.shared {
            sharedRows = fresh.shared.rows
            sharedRemoved = fresh.shared.removedPresets
            sharesDrakkarFolder = fresh.shared.drakkarFolder
        }
        dropSharedFromOwn()
    }
}
