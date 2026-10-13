import DrakkarServices
import Foundation

/// The services of the Files mode on top of the project's own; tests pass fakes.
package struct FilesServices: Sendable {
    /// Reads, writes and searches files.
    package var files: any ProjectFiles
    /// Makes the language servers of a repository root; one pool serves a project.
    package var languageServers: @Sendable (URL) -> any LanguageServerProvider

    package init(
        files: any ProjectFiles,
        languageServers: @escaping @Sendable (URL) -> any LanguageServerProvider
    ) {
        self.files = files
        self.languageServers = languageServers
    }
}
