import DrakkarModel
import Foundation
import os

/// Keeps the state Drakkar restores on the next launch.
package protocol AppStateStore: Sendable {
    /// Reads the saved state.
    ///
    /// A broken file is moved aside before the error is thrown, so the next save does not erase
    /// what may still be fixed by hand. A file that cannot be read, or is of another version,
    /// stays where it is and turns saving off for this run.
    ///
    /// - Returns: The state, or `nil` when nothing was saved yet.
    /// - Throws: `PersistenceError` when the file cannot be read, is broken, or is of another version.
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
    /// The file on disk is one this run must not replace: unreadable, or of another version.
    private var keepsFile = false
    /// What the file holds, as last read or written; `nil` before it is read.
    private var known: AppState?
    /// Why the read the host made for the preferences failed: the next ``load()`` reports it, as the file it
    /// read may be set aside since.
    private var failure: PersistenceError?
    private static let log = Logger(subsystem: "dev.drakkar", category: "app")

    /// Creates a store on `file`.
    package init(file: URL) {
        self.file = file
    }

    /// Creates a store on `state.json` in `folder`.
    package init(folder: AppSupportFolder) {
        self.init(file: folder.file("state.json"))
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
        // A newer layout could hold what this version does not know, and the next save would erase it; an older one
        // is for `Scripts/migrate_data_to_remote_mode.py` to convert, with Drakkar quit. Either stays as it is.
        guard version == AppState.currentVersion else {
            keepsFile = true
            if version < AppState.currentVersion {
                Self.log.error("state.json of version \(version, privacy: .public) is older than this Drakkar reads")
            }
            throw .unsupportedVersion(path: path, version: version)
        }
        do {
            let state = try JSONDecoder().decode(AppState.self, from: data)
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
