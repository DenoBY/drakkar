import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import os

/// Where this Mac's host keeps its projects' data: the app's data folder, in the files the app always kept them in.
enum ThisMacStorage {
    private nonisolated static let log = Logger(subsystem: "dev.drakkar", category: "storage")

    /// The storage of this Mac's host: `backlog/` and `review-notes/` in `folder`, the projects' preferences in
    /// `state.json` through `appState`, the app's own store of that file, so the file has one writer.
    ///
    /// - Parameters:
    ///   - folder: The app's data folder.
    ///   - appState: The store of `state.json` the app saves its windows with.
    /// - Returns: The storage, for the host's engine.
    static func storage(in folder: AppSupportFolder, appState: FileAppStateStore) -> HostStorage {
        HostStorage(folder: folder.url, preferences: AppStatePreferences(store: appState))
    }

    /// Logs a call of a store that failed: the store keeps going without it.
    nonisolated static let failed: StorageFailure = { method, error in
        log.error("\(method, privacy: .public) failed: \(error.kind, privacy: .public)")
    }
}

/// The projects' preferences of this Mac's host in the app's `state.json`, beside the app's own state.
private nonisolated struct AppStatePreferences: PreferencesBacking {
    let store: FileAppStateStore

    private nonisolated static let log = Logger(subsystem: "dev.drakkar", category: "storage")

    func loadPreferences() async -> [ProjectPreferences] {
        await store.loadPreferences()
    }

    func savePreferences(_ entries: [ProjectPreferences]) async {
        do {
            try await store.savePreferences(entries)
        } catch {
            Self.log.error("Saving the project preferences failed: \(String(describing: error), privacy: .private)")
        }
    }
}
