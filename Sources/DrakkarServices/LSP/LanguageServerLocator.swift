import DrakkarCore
import DrakkarModel
import Foundation

/// This Mac's side of language servers: the user's `lsp.json`, `${env:…}`, this Mac's home and caches.
///
/// The home and caches are what this Mac's host gives its servers; a machine's own lookups (programs, project roots)
/// are its host's (`LanguageServerMachine`).
package struct LanguageServerLocator: Sendable {
    /// The app's environment, for `${env:VAR}`.
    package var environment: [String: String]
    /// This Mac's home, which its host gives servers as `${HOME}`.
    package var homeDirectory: String
    /// `~/Library/Application Support/Drakkar/lsp.json`.
    package var userConfigPath: String
    /// Where this Mac's servers keep their per-project index (`${CACHE}`).
    package var cacheDirectory: String

    /// Relative path of the per-repository override.
    package static let projectConfigPath = DrakkarFolder.workspacePath + "/lsp.json"

    package init(environment: [String: String], homeDirectory: String, userConfigPath: String, cacheDirectory: String) {
        self.environment = environment
        self.homeDirectory = homeDirectory
        self.userConfigPath = userConfigPath
        self.cacheDirectory = cacheDirectory
    }

    /// The locator for the running app: its environment and standard Library folders.
    package static func standard() -> LanguageServerLocator {
        let manager = FileManager.default
        let home = manager.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "Drakkar/lsp.json").path(percentEncoded: false)
        let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: "Drakkar/lsp").path(percentEncoded: false)
        return LanguageServerLocator(
            environment: SessionEnvironment.current,
            homeDirectory: home,
            userConfigPath: support ?? home + "/Library/Application Support/Drakkar/lsp.json",
            cacheDirectory: caches ?? home + "/Library/Caches/Drakkar/lsp"
        )
    }

    /// The locator for a launch that keeps everything in its own data folder, such as an end-to-end
    /// scenario: `lsp.json` and the caches inside `folder`, `~` at `home`.
    package static func inside(_ folder: AppSupportFolder, home: URL) -> LanguageServerLocator {
        LanguageServerLocator(
            environment: SessionEnvironment.current,
            homeDirectory: FilePaths.plainPath(of: home),
            userConfigPath: folder.file("lsp.json").path(percentEncoded: false),
            cacheDirectory: folder.url.appending(path: "Caches/lsp", directoryHint: .notDirectory)
                .path(percentEncoded: false)
        )
    }
}

extension LanguageServerSearch {
    /// The `${CACHE}` directory for a server and root on the machine: the folder name for readability plus a hash
    /// of the path, so two projects with the same name do not share an index.
    package func indexDirectory(language: String, root: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in root.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        let name = (root as NSString).lastPathComponent
        let digest = String(hash, radix: 16).prefix(8)
        return "\(cacheFolder)/index/\(language)/\(name.isEmpty ? "repo" : name)-\(digest)"
    }

    /// Placeholder values for a server started in `root` on the machine.
    ///
    /// - Parameters:
    ///   - language: The registry language of the server.
    ///   - root: Its project root on the machine.
    ///   - environment: This Mac's environment, which the user's `lsp.json` names in `${env:VAR}`.
    /// - Returns: The values of `${ROOT}`, `${CACHE}`, `${HOME}` and `${env:VAR}`.
    package func placeholders(language: String, root: String, environment: [String: String]) -> PlaceholderValues {
        PlaceholderValues(
            root: root,
            cache: indexDirectory(language: language, root: root),
            home: home,
            environment: environment
        )
    }
}
