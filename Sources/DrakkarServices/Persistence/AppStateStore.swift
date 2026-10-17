import Foundation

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
    /// - Throws: `PersistenceError.writeFailed`.
    func save(_ state: AppState) async throws(PersistenceError)
}

/// `AppStateStore` on a versioned JSON file, by default `~/Library/Application Support/Drakkar/state.json`.
package actor FileAppStateStore: AppStateStore {
    private let file: URL
    /// The file on disk is one this run must not replace: unreadable, or from a newer Drakkar.
    private var keepsFile = false

    package init(file: URL) {
        self.file = file
    }

    /// Creates a store on `state.json` in `folder`.
    package init(folder: AppSupportFolder) {
        self.init(file: folder.file("state.json"))
    }

    package func load() throws(PersistenceError) -> AppState? {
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
        do {
            var state = try JSONDecoder().decode(AppState.self, from: data)
            state.version = AppState.currentVersion
            return state
        } catch {
            throw setAside(reason: error.localizedDescription)
        }
    }

    package func save(_ state: AppState) throws(PersistenceError) {
        guard !keepsFile else { return }
        var state = state
        state.version = AppState.currentVersion
        try JSONFile.write(JSONFile.encode(state, for: file), to: file)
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
