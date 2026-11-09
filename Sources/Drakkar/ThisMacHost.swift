import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import os

/// What the composition root gives this Mac's host and its clients: where the host keeps its projects' data, and
/// the log of calls the clients answer without.
enum ThisMacHost {
    private nonisolated static let log = Logger(subsystem: "dev.drakkar", category: "host")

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

    /// Logs a call to the host that failed and that its client answers without, such as with an empty result.
    nonisolated static let failed: CallFailure = { method, error in
        log.error("\(method, privacy: .public) failed: \(error.kind, privacy: .public)")
    }

    /// The probe of files whose repositories in a folder the host of `client` finds; one it cannot reach finds
    /// none, and the failure is logged.
    nonisolated static func fileProbe(of client: HostClient) -> SystemFileProbe {
        let files = HostProjectFiles(client: client, failed: failed)
        return SystemFileProbe { folder in
            do {
                return try await files.nestedRepositories(in: folder)
            } catch {
                log.error("files.nestedRepositories failed: \(String(describing: error), privacy: .private)")
                return []
            }
        }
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
