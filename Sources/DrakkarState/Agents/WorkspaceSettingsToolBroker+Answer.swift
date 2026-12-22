import DrakkarModel
import DrakkarServices
import Foundation

extension WorkspaceSettingsToolBroker {
    /// The answer of a save: what it did, the lines left out, those that wait for Allow and why, those shared
    /// already, and the synced lines not saved.
    static func answer(
        _ saved: Saved,
        waiting: Waiting,
        dropped: [String],
        synced: SyncedLines,
        folderNote: String?
    ) -> JSONValue {
        let asked = waiting.shared
        let sharedNote = asked.asked.isEmpty ? nil : WorkspaceSettingsWords.sharedSavedNote
        let note = [saved.note, sharedNote, folderNote].compactMap(\.self).filter { !$0.isEmpty }
            .joined(separator: " ")
        var json: [String: JSONValue] = ["note": .string(note)]
        if !dropped.isEmpty { json["dropped"] = .array(dropped.map(JSONValue.string)) }
        let waitingEntries =
            saved.waiting.map { waitingEntry($0, files: waiting.files[$0.path] ?? []) }
            + asked.asked.map(sharedWaitingEntry)
        if !waitingEntries.isEmpty { json["waiting"] = .array(waitingEntries) }
        if !asked.already.isEmpty { json["already_shared"] = .array(asked.already.map(JSONValue.string)) }
        if !synced.refused.isEmpty {
            json["not_synced"] = .array(
                synced.refused.map { line in .object(["path": .string(line.path), "reason": .string(line.reason)]) }
            )
        }
        return .object(json)
    }

    /// One line of the answer's `waiting`: the line, and for a copied one its mode and the files git sees.
    static func waitingEntry(_ row: CopyRow, files: [String]) -> JSONValue {
        switch row.mode {
        case .sync:
            return .object(["path": .string(row.path), "reason": .string(waitingReason(sync: row.path))])
        case .copy:
            return .object([
                "path": .string(row.path),
                "mode": .string(row.mode.rawValue),
                "files": .array(files.map(JSONValue.string)),
                "reason": .string(waitingReason(copyFiles: files)),
            ])
        }
    }

    /// One line of the answer's `waiting` the agent asked every machine to keep the same.
    static func sharedWaitingEntry(_ row: CopyRow) -> JSONValue {
        .object([
            "path": .string(row.path),
            "mode": .string(row.mode.rawValue),
            "shared": .bool(true),
            "reason": .string(WorkspaceSettingsWords.sharedWaitingReason),
        ])
    }

    /// What happens to the synced line `path` the user has yet to allow.
    static func waitingReason(sync path: String) -> String {
        "Waits for the user's Allow in Workspace settings: then \(path) goes to .git/info/exclude on this Mac and "
            + "syncs."
    }

    /// What happens to the files `files` git sees of a copied line the user has yet to allow.
    static func waitingReason(copyFiles files: [String]) -> String {
        WorkspaceSettingsWords.waitingReason(copyFiles: files, on: "this Mac")
    }

    /// The answer of a save on this Mac; `waits` when entries of the copy list wait for the user's Allow.
    static func savedOnThisMac(waits: Bool, removes: Bool, newText: Bool) -> String {
        "Saved on this Mac. \(appliesNow(waits: waits))" + (removes ? " \(removedNote(newText: newText))" : "")
    }

    static func savedBeside(copyListFile file: String, removes: Bool, newText: Bool) -> String {
        "Saved on this Mac. The copy list is read from \(file); edit that file to change it. The commands wait for "
            + "the user's Allow." + (removes ? " \(removedNote(newText: newText))" : "")
    }

    /// The answer of a save to the project's file; `waits` when entries of the copy list wait for the user's
    /// Allow, `removes` when a command the file holds waits to go.
    static func savedToFile(waits: Bool, removes: Bool, newText: Bool) -> String {
        "Saved to \(WorkspaceConfig.relativePath). \(appliesNow(waits: waits))"
            + (removes
                ? " \(removedNote(newText: newText)) A removed command stays in the file until then, so there is nothing to "
                    + "commit for it yet."
                : "")
    }

    /// What a removal means until Allow: beside a new text nothing runs, as the commands are allowed as one set.
    static func removedNote(newText: Bool) -> String {
        WorkspaceSettingsWords.removedNote(newText: newText)
    }

    static func appliesNow(waits: Bool) -> String {
        waits
            ? "The copy list applies now, but for its entries in waiting; those and the commands wait for the user's "
                + "Allow."
            : "The copy list applies now; the commands wait for the user's Allow."
    }

    static let unchanged = "Nothing changed."

    static let carriedOnThisMac =
        ".drakkar/workspace/ is kept out of git and copied into workspaces and agent copies by Drakkar."

    /// What Drakkar does with `.drakkar/workspace/` beside the project's file, for the agent; `nil` when there is
    /// nothing to say: no scripts going to git with the file, or git could not tell.
    static func fileFolderNote(_ folder: DrakkarFolderFiles, sharing: WorkspaceFileSharing) -> String? {
        switch (folder.isTracked, sharing) {
        case (true, _):
            return ".drakkar/workspace/ is in git: new or changed scripts there are changes to commit with the code."
        case (false, .keptLocal):
            return
                ".drakkar/workspace/ is kept out of git (Kept local); Drakkar copies it into workspaces and agent copies."
        case (false, .committed) where !folder.scripts.isEmpty:
            return
                "The commands use the scripts in .drakkar/workspace/ (\(folder.scripts.joined(separator: ", "))); they go "
                + "to git with workspace.json (Committed). Do not commit them unless the user asks."
        default:
            return nil
        }
    }

    static func text(of error: any Error) -> String {
        switch error {
        case WorkspaceFilesError.changedMeanwhile: "\(ErrorText.of(error)) Call save_workspace_settings again."
        case is WorkspaceFilesError: ErrorText.of(error)
        default: "Could not save the workspace settings: \(ErrorText.of(error))"
        }
    }
}
