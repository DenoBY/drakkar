import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// The services of the files (tree, file tabs) on top of the project's own; tests pass fakes.
package struct FilesServices: Sendable {
    /// Reads, writes and searches files.
    package var files: any ProjectFiles
    /// Makes the language servers of a repository root; one pool serves a project.
    package var languageServers: @Sendable (URL) -> any LanguageServerProvider
    /// The pause before a crashed language server starts again; it doubles with each crash.
    package var serverRestartPause: Duration
    /// Waits out the pause before a restart, returning early when the restart is cancelled; tests
    /// hold it until they let the restart go.
    package var waitBeforeRestart: @Sendable (Duration) async -> Void
    /// Whether a started server can tell which members its project uses; read once per start.
    package var projectIndex: @Sendable (LanguageServerKey) async -> Bool
    /// Waits out a pause of a rename that asks the language servers, returning early when cancelled; tests hold
    /// it until they let it go.
    package var waitDuringRename: @Sendable (Duration) async -> Void

    package init(
        files: any ProjectFiles,
        languageServers: @escaping @Sendable (URL) -> any LanguageServerProvider,
        serverRestartPause: Duration = .seconds(1),
        waitBeforeRestart: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        projectIndex: @escaping @Sendable (LanguageServerKey) async -> Bool = { await ProjectIndex.isReady(for: $0) },
        waitDuringRename: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.files = files
        self.languageServers = languageServers
        self.serverRestartPause = serverRestartPause
        self.waitBeforeRestart = waitBeforeRestart
        self.projectIndex = projectIndex
        self.waitDuringRename = waitDuringRename
    }
}
