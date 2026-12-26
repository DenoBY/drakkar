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

    /// Writes the files this Mac's agents start with, as the host writes a server's: its profile has every file and
    /// the `claude` shim of the shells of `shim`.
    ///
    /// What could not be written besides the settings is logged and left out: agents then start without the tools,
    /// shells without status.
    ///
    /// - Parameters:
    ///   - endpoint: The hook server's address and token.
    ///   - folder: The app's data folder.
    ///   - shim: The shell integration to write the `claude` shim into; `nil` writes none.
    ///   - home: The home folder whose install folders the shim tries when `claude` is not on `PATH`.
    ///   - claude: The program the shim runs in place of the user's `claude`; `nil` looks for theirs.
    ///   - env: The variables the settings files put over the user's and the project's: the proxy Drakkar sets, else
    ///     the exceptions that keep the hooks out of the user's own.
    /// - Returns: The files written.
    /// - Throws: ``AgentFileFailure`` when the hook settings could not be written.
    nonisolated static func writeAgentFiles(
        for endpoint: HookEndpoint,
        in folder: AppSupportFolder,
        shim: ShellIntegration?,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        claude: URL? = nil,
        env: [String: String] = [:]
    ) throws -> ClaudeLaunchFiles {
        let profile = ClaudeAgentSupport.Profile.mac(.thisMac(shim: shim, home: home, claude: claude), env: env)
        let written = try ClaudeAgentSupport.write(for: endpoint.address, profile: profile, in: folder.url)
        for failure in written.leftOut {
            agentLog.error(
                "Not written: \(failure.reason)",
                detail: failure.path
            )
        }
        return ClaudeLaunchFiles(
            settings: written.settings,
            mcpConfig: written.mcpConfig,
            cleanSettings: written.cleanSettings
        )
    }

    private nonisolated static let agentLog = DrakkarLog(.agents)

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
