import DrakkarCore
import Foundation

/// File-system lookups for language servers: binaries, project roots, config files, caches.
package struct LanguageServerLocator: Sendable {
    /// The app's environment; servers inherit it with a completed `PATH`.
    package var environment: [String: String]
    package var homeDirectory: String
    /// `~/Library/Application Support/Drakkar/lsp.json`.
    package var userConfigPath: String
    /// Where servers keep their per-project index (`${CACHE}`).
    package var cacheDirectory: String

    /// Places outside the Dock-launched app's `PATH` where interpreters and servers live; npm
    /// servers are `#!/usr/bin/env node` scripts that die before their first message without node.
    static let runtimePaths = ["/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin", "~/.cargo/bin", "~/go/bin"]
    /// Keg-only formulae (llvm with its clangd) are not linked into `PATH` but live here.
    static let kegOnlyRoots = ["/opt/homebrew/opt", "/usr/local/opt"]
    /// Relative path of the per-repository override.
    package static let projectConfigPath = ".drakkar/lsp.json"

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
            homeDirectory: (home.path(percentEncoded: false) as NSString).standardizingPath,
            userConfigPath: folder.file("lsp.json").path(percentEncoded: false),
            cacheDirectory: folder.url.appending(path: "Caches/lsp", directoryHint: .isDirectory)
                .path(percentEncoded: false)
        )
    }

    /// The environment for a server: the app's, `PATH` completed with `runtimePaths`, plus `extra`.
    package func serverEnvironment(extra: [String: String] = [:]) -> [String: String] {
        var result = environment
        result["PATH"] = searchPath().joined(separator: ":")
        result.merge(extra) { _, new in new }
        return result
    }

    /// Directories searched for binaries, in order.
    ///
    /// Only absolute `PATH` entries are kept: an empty or relative one (`.`, `node_modules/.bin`)
    /// is resolved from the server's working directory, which is the project, and a file named
    /// `node` there would win over the real node.
    func searchPath() -> [String] {
        let present = (environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        let additions = Self.runtimePaths.map(expandTilde).filter { path in
            !present.contains(path) && isDirectory(path)
        }
        return present + additions
    }

    /// Finds an executable by name; a name with a slash is checked as a path.
    package func executable(named name: String) -> String? {
        let manager = FileManager.default
        if name.contains("/") {
            let path = expandTilde(name)
            return manager.isExecutableFile(atPath: path) ? path : nil
        }
        for directory in searchPath() {
            let candidate = directory + "/" + name
            if manager.isExecutableFile(atPath: candidate) { return candidate }
        }
        for root in Self.kegOnlyRoots {
            let formulae = (try? manager.contentsOfDirectory(atPath: root))?.sorted() ?? []
            for formula in formulae {
                let candidate = "\(root)/\(formula)/bin/\(name)"
                if manager.isExecutableFile(atPath: candidate) { return candidate }
            }
        }
        return nil
    }

    /// Finds the project root for a file: the nearest ancestor with a root marker, never above
    /// the repository root; a file of an installed dependency (`vendor/`, `node_modules/`) belongs
    /// to the project that installed it.
    ///
    /// - Parameters:
    ///   - file: Absolute path of the file.
    ///   - spec: The server, for its markers and roots mode.
    ///   - repositoryRoot: The git root; also the answer when nothing is found.
    /// - Returns: The absolute project root.
    package func projectRoot(for file: String, spec: LanguageServerSpec, repositoryRoot: String) -> String {
        guard spec.rootsMode == .nearest, !spec.roots.isEmpty else { return repositoryRoot }
        return ProjectRoot.resolve(
            directory: Self.standardized(isDirectory(file) ? file : (file as NSString).deletingLastPathComponent),
            repositoryRoot: Self.standardized(repositoryRoot)
        ) { folder in
            spec.roots.contains { FileManager.default.fileExists(atPath: folder + "/" + $0) }
        }
    }

    /// The `${CACHE}` directory for a server and root: the folder name for readability plus a
    /// hash of the path, so two projects with the same name do not share an index.
    package func indexDirectory(language: String, root: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in root.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        let name = (root as NSString).lastPathComponent
        let digest = String(hash, radix: 16).prefix(8)
        return "\(cacheDirectory)/index/\(language)/\(name.isEmpty ? "repo" : name)-\(digest)"
    }

    /// Placeholder values for a server started in `root`.
    package func placeholders(language: String, root: String) -> PlaceholderValues {
        PlaceholderValues(
            root: root,
            cache: indexDirectory(language: language, root: root),
            home: homeDirectory,
            environment: environment
        )
    }

    private func expandTilde(_ path: String) -> String {
        path.hasPrefix("~/") ? homeDirectory + path.dropFirst() : path
    }

    private func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    private static func standardized(_ path: String) -> String {
        (path as NSString).standardizingPath
    }
}
