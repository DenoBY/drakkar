import DrakkarModel
import Foundation
import os

/// Keeps the state Drakkar restores on the next launch.
package protocol AppStateStore: Sendable {
    /// Reads the saved state.
    ///
    /// A broken file is moved aside before the error is thrown, so the next save does not erase
    /// what may still be fixed by hand. A file that cannot be read, or comes from a newer Drakkar,
    /// stays where it is and turns saving off for this run.
    ///
    /// - Returns: The state, or `nil` when nothing was saved yet.
    /// - Throws: `PersistenceError` when the file cannot be read, is broken, or comes from a newer
    ///   Drakkar.
    func load() async throws(PersistenceError) -> AppState?

    /// Replaces the saved state; does nothing while ``load()`` left a file in place that this
    /// Drakkar must not replace.
    ///
    /// The state's `projectPreferences` and `workspaceGroups` are not the app's to save: the host of this Mac keeps
    /// them.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    func save(_ state: AppState) async throws(PersistenceError)
}

/// `AppStateStore` on a versioned JSON file, by default `~/Library/Application Support/Drakkar/state.json`.
///
/// The file also holds the projects' preferences and the workspaces of several repositories, which belong to this
/// Mac's host: the host keeps them through ``loadPreferences()`` and ``savePreferences(_:)``, ``loadGroups()`` and
/// ``saveGroups(_:)``, and ``save(_:)`` keeps what the host last wrote, so the file has one writer.
package actor FileAppStateStore: AppStateStore {
    private let file: URL
    /// The file on disk is one this run must not replace: unreadable, or from a newer Drakkar.
    private var keepsFile = false
    /// What the file holds, as last read or written; `nil` before it is read.
    private var known: AppState?
    /// Why the read the host made for the preferences failed: the next ``load()`` reports it, as the file it
    /// read may be set aside since.
    private var failure: PersistenceError?
    /// The copy of the data folder made before a file of an older layout is written anew; `nil` makes none.
    private let backup: DataFolderBackup?

    private static let log = Logger(subsystem: "dev.drakkar", category: "app")

    /// Creates a store on `file`.
    ///
    /// - Parameters:
    ///   - file: The file.
    ///   - backup: The copy of the data folder to make before a file of an older layout is first written anew;
    ///     `nil` makes none.
    package init(file: URL, backup: DataFolderBackup? = nil) {
        self.file = file
        self.backup = backup
    }

    /// Creates a store on `state.json` in `folder`, which is backed up before the file of an older layout is first
    /// written anew.
    package init(folder: AppSupportFolder) {
        self.init(file: folder.file("state.json"), backup: DataFolderBackup(folder: folder))
    }

    package func load() throws(PersistenceError) -> AppState? {
        if let failure {
            self.failure = nil
            throw failure
        }
        return try read()
    }

    private func read() throws(PersistenceError) -> AppState? {
        let data: Data
        do {
            guard let read = try JSONFile.read(file) else { return nil }
            data = read
        } catch {
            keepsFile = true
            throw error
        }
        let path = file.path(percentEncoded: false)
        let version: Int
        do {
            version = try JSONDecoder().decode(Header.self, from: data).version
        } catch {
            throw setAside(reason: error.localizedDescription)
        }
        // Reading a newer layout could drop what this version does not know, and the next save
        // would erase it for the newer Drakkar too.
        guard version <= AppState.currentVersion else {
            keepsFile = true
            throw .unsupportedVersion(path: path, version: version)
        }
        // An older Drakkar does not read the file once it takes this layout: going back is putting the copy back.
        // Without the copy the file stays as it is this run, and the next one tries again.
        if version < AppState.currentVersion, let backup, !backup.make(beforeFormat: AppState.currentVersion) {
            keepsFile = true
        }
        do {
            var state = try JSONDecoder().decode(AppState.self, from: data)
            state.version = AppState.currentVersion
            known = state
            return state
        } catch {
            throw setAside(reason: error.localizedDescription)
        }
    }

    package func save(_ state: AppState) throws(PersistenceError) {
        var state = state
        state.projectPreferences = known?.projectPreferences ?? []
        state.workspaceGroups = known?.workspaceGroups ?? []
        try write(state)
    }

    /// Reads the workspaces of several repositories the file holds, for this Mac's host.
    ///
    /// - Returns: The records; empty when the file has none or cannot be read.
    package func loadGroups() -> [WorkspaceGroup] {
        readForPreferences()
        return known?.workspaceGroups ?? []
    }

    /// Replaces the workspaces of several repositories in the file, the rest as it was, for this Mac's host; does
    /// nothing while the file is one this Drakkar must not replace.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func saveGroups(_ groups: [WorkspaceGroup]) throws(PersistenceError) {
        readForPreferences()
        var state = known ?? AppState()
        state.workspaceGroups = groups
        try write(state)
    }

    /// Reads the projects' preferences the file holds, for this Mac's host.
    ///
    /// - Returns: The entries; empty when the file has none or cannot be read.
    package func loadPreferences() -> [ProjectPreferences] {
        readForPreferences()
        return known?.projectPreferences ?? []
    }

    /// Replaces the projects' preferences in the file, the rest as it was, for this Mac's host; does nothing
    /// while the file is one this Drakkar must not replace.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func savePreferences(_ entries: [ProjectPreferences]) throws(PersistenceError) {
        readForPreferences()
        var state = known ?? AppState()
        state.projectPreferences = entries
        try write(state)
    }

    /// Reads the file once for the host, before the app does: a failure is logged and kept for the app's
    /// ``load()``.
    private func readForPreferences() {
        guard known == nil, failure == nil else { return }
        do {
            _ = try read()
        } catch {
            Self.log.error("Reading the app state failed: \(String(describing: error), privacy: .private)")
            failure = error
        }
    }

    private func write(_ state: AppState) throws(PersistenceError) {
        guard !keepsFile else { return }
        var state = state
        state.version = AppState.currentVersion
        try JSONFile.write(JSONFile.encode(state, for: file), to: file)
        known = state
    }

    /// Moves the broken file aside, or keeps it in place when it cannot be moved.
    private func setAside(reason: String) -> PersistenceError {
        if JSONFile.setAside(file) == nil { keepsFile = true }
        return .invalidData(path: file.path(percentEncoded: false), reason: reason)
    }

    private struct Header: Decodable {
        var version: Int
    }
}
