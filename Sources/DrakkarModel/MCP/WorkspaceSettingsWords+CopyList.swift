#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// Where `workspace_settings` says the settings are kept, what each line of the copy list does or waits for, and what
// Drakkar brings into every workspace itself: the same words for the Mac's agents and a server's.
extension WorkspaceSettingsWords {
    /// Where the settings are kept: the project's file, Committed or Kept local, or Drakkar's own settings on
    /// `ownSettings`, such as `This Mac`.
    package static func storedIn(inFile: Bool, sharing: WorkspaceFileSharing, ownSettings: String) -> String {
        guard inFile else { return "\(ownSettings): in Drakkar's own settings, not in the repository" }
        switch sharing {
        case .committed: return "Project: \(WorkspaceConfig.relativePath), Committed (goes to git with the code)"
        case .keptLocal:
            return "Project: \(WorkspaceConfig.relativePath), Kept local (.drakkar/workspace/ is kept out of git)"
        }
    }

    /// One line of the copy list: its path and mode, why a synced one is not synced, and what of a copied one
    /// waits.
    ///
    /// - Parameters:
    ///   - row: The line.
    ///   - lines: What the main checkout says of the list's lines.
    ///   - machine: The project's machine as the agent knows it, such as `this Mac`.
    ///   - shared: True for a line every machine of the project keeps the same.
    /// - Returns: The line's object for the agent.
    package static func copyEntry(of row: CopyRow, lines: CopyListFacts, machine: String, shared: Bool = false)
        -> JSONValue
    {
        var object: [String: JSONValue] = ["path": .string(row.path), "mode": .string(row.mode.rawValue)]
        // Kept the same on every machine of the project by the user: a save of the agent's lines leaves it as it is.
        if shared { object["shared"] = .bool(true) }
        if row.mode == .copy, lines.awaitsAllow(copyLine: row.path) {
            object["note"] = .string(waitingReason(copyFiles: lines.visiblePaths(copyLine: row.path), on: machine))
        } else if row.mode == .sync, lines.awaitsAllow(row.path) {
            object["note"] =
                "waits for the user's Allow: git does not ignore it here, so new workspaces do not sync it yet"
        } else if row.mode == .sync, !lines.canSync(row.path) {
            object["note"] = "git does not ignore it here, so new workspaces do not sync it"
        }
        return .object(object)
    }

    /// What happens to the files `files` git sees of a copied line the user has yet to allow, on `machine`.
    package static func waitingReason(copyFiles files: [String], on machine: String) -> String {
        guard !files.isEmpty else {
            return "Git could not tell which files of the entry it sees, so the entry waits for the user's Allow in "
                + "Workspace settings. Until then new workspaces and agent copies do not get the files git sees of it."
        }
        let one = files.count == 1
        return "Git sees \(WorkspaceTaskArguments.list(files)), so the entry waits for the user's Allow in Workspace "
            + "settings: then \(one ? "it goes" : "they go") to .git/info/exclude on \(machine) and "
            + "\(one ? "is" : "are") copied into new workspaces. Until then new workspaces and agent copies do not get "
            + "\(one ? "it" : "them")."
    }

    /// What reaches every workspace without the copy list: `.drakkar/workspace/`.
    package static func brought(folder: DrakkarFolderFiles, inFile: Bool, sharing: WorkspaceFileSharing)
        -> [JSONValue]
    {
        let scripts = folder.scripts.joined(separator: ", ")
        if folder.isCarried(inProjectFile: inFile, keptLocal: sharing == .keptLocal) {
            return [
                .string(".drakkar/workspace/ (\(scripts)): kept out of git, copied into every workspace and agent copy")
            ]
        }
        guard !folder.scripts.isEmpty else { return [] }
        return [
            .string(
                ".drakkar/workspace/ (\(scripts)): each setup and teardown runs with the main checkout's copy of it"
            )
        ]
    }

    /// The synced lines `sync` and copied lines `copy` that wait for the user's Allow, the lines `shared` an agent
    /// asked every machine to keep the same, the commands `pending` the user did not type, and an agent's request about
    /// the commands, `asked`; `nil` when nothing waits.
    package static func waitingForAllow(
        sync: [String],
        copy: [String],
        shared: SharedCopyList = SharedCopyList(),
        commands pending: WorkspaceCommandsAwaitingAllow?,
        asked: AskedWorkspaceCommands?
    ) -> [String: JSONValue]? {
        var object: [String: JSONValue] = [:]
        if !sync.isEmpty { object["sync"] = .array(sync.map(JSONValue.string)) }
        if !copy.isEmpty { object["copy"] = .array(copy.map(JSONValue.string)) }
        if !shared.rows.isEmpty {
            object["shared"] = .array(
                shared.rows.map { .object(["path": .string($0.path), "mode": .string($0.mode.rawValue)]) }
            )
        }
        if let pending { object.merge(waiting(pending)) { $1 } }
        if let asked { object["request"] = request(asked) }
        return object.isEmpty ? nil : object
    }
}
