import Foundation

/// Keeps the state Drakkar restores on the next launch.
package protocol AppStateStore: Sendable {
    /// Reads the saved state.
    ///
    /// - Returns: The state, or `nil` when nothing was saved yet.
    /// - Throws: `PersistenceError` when the file cannot be read, is broken, or comes from a newer
    ///   Drakkar.
    func load() async throws(PersistenceError) -> AppState?

    /// Replaces the saved state.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    func save(_ state: AppState) async throws(PersistenceError)
}

/// `AppStateStore` on a versioned JSON file, by default `~/Library/Application Support/Drakkar/state.json`.
package actor FileAppStateStore: AppStateStore {
    private let file: URL

    package init(file: URL) {
        self.file = file
    }

    /// Creates a store on `state.json` in `folder`.
    package init(folder: AppSupportFolder) {
        self.init(file: folder.file("state.json"))
    }

    package func load() throws(PersistenceError) -> AppState? {
        guard let data = try JSONFile.read(file) else { return nil }
        let path = file.path(percentEncoded: false)
        let version: Int
        do {
            version = try JSONDecoder().decode(Header.self, from: data).version
        } catch {
            throw .invalidData(path: path, reason: error.localizedDescription)
        }
        // Reading a newer layout could drop what this version does not know, and the next save
        // would erase it for the newer Drakkar too.
        guard version <= AppState.currentVersion else { throw .unsupportedVersion(path: path, version: version) }
        do {
            var state = try JSONDecoder().decode(AppState.self, from: data)
            state.version = AppState.currentVersion
            return state
        } catch {
            throw .invalidData(path: path, reason: error.localizedDescription)
        }
    }

    package func save(_ state: AppState) throws(PersistenceError) {
        var state = state
        state.version = AppState.currentVersion
        try JSONFile.write(JSONFile.encode(state, for: file), to: file)
    }

    private struct Header: Decodable {
        var version: Int
    }
}
