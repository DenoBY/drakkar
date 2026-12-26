import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What the composition root gives this Mac's host and its clients: where the host keeps its projects' data, and
/// the log of calls the clients answer without.
enum ThisMacHost {
    private nonisolated static let log = DrakkarLog(.host)

    /// The storage of this Mac's host, in the app's data folder as a server's host keeps it in its own: the
    /// projects' preferences and the workspaces of several repositories read from `state.json` while they have no
    /// files of their own.
    static func storage(in folder: AppSupportFolder) -> HostStorage {
        HostStorage.inFolder(folder.url, splitFrom: folder.file(FileAppStateStore.fileName), log: storageLog)
    }

    /// Writes the projects' preferences and the workspaces of several repositories that `state.json` of v0.4.0
    /// still holds to the host's files, before anything writes `state.json` over.
    ///
    /// - Returns: False when one was not written: `state.json` must then stay as it is this run.
    static func takeFromAppState(in folder: AppSupportFolder) -> Bool {
        HostStorage.takeSplit(in: folder.url, from: folder.file(FileAppStateStore.fileName), log: storageLog)
    }

    private nonisolated static let storageLog = DrakkarLog(.storage)

    /// Logs a call to the host that failed and that its client answers without, such as with an empty result.
    nonisolated static let failed: CallFailure = { method, error in
        log.error("\(method) failed: \(error.kind)")
    }

    /// The probe of files the host of `client` answers: what is at a path, unknown when the host cannot be asked,
    /// and the repositories in a folder, none then; the failures are logged.
    nonisolated static func fileProbe(of client: HostClient) -> HostFileProbe {
        let files = HostProjectFiles(client: client, failed: failed)
        return HostFileProbe { url in
            do {
                return try await files.kind(of: url)
            } catch {
                log.error("files.kind failed", error: error)
                throw error
            }
        } nestedRepositories: { folder in
            do {
                return try await files.nestedRepositories(in: folder)
            } catch {
                log.error("files.nestedRepositories failed", error: error)
                return []
            }
        }
    }
}
