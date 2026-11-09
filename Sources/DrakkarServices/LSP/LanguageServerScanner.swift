import DrakkarCore
import DrakkarModel
import Foundation
import os

/// Looks for every configured language server, for Settings › Languages.
package protocol LanguageServerScanning: Sendable {
    /// `~/Library/Application Support/Drakkar/lsp.json`.
    var userConfigPath: String { get }
    /// Reads the user's `lsp.json` and looks for the binary of every entry.
    func scan() async -> LanguageServerScan
    /// Creates the user's `lsp.json` with an empty list when it is missing.
    ///
    /// - Throws: A file-system error when the folder or file cannot be written.
    func createUserConfigIfMissing() async throws
}

/// The scanner of the running app: the same lookups the editor makes before it starts a server, by this Mac's host.
package struct SystemLanguageServerScanner: LanguageServerScanning {
    private let locator: LanguageServerLocator
    private let machine: any LanguageServerMachine
    private static let log = Logger(subsystem: "dev.drakkar", category: "lsp")
    /// What a new `lsp.json` holds: no overrides.
    private static let emptyConfig = Data("{\n  \"servers\": {}\n}\n".utf8)

    /// Creates a scanner with the locator the editor uses.
    ///
    /// - Parameters:
    ///   - locator: The user's `lsp.json`.
    ///   - machine: This Mac's host, which finds the programs.
    package init(locator: LanguageServerLocator, machine: any LanguageServerMachine) {
        self.locator = locator
        self.machine = machine
    }

    package var userConfigPath: String { locator.userConfigPath }

    @concurrent
    package func scan() async -> LanguageServerScan {
        let entries = LanguageServerCatalog.entries(builtIn: BuiltInLanguageServers.file, user: userConfig())
        guard let surroundings = try? await machine.find([]) else {
            return LanguageServerScan(entries: entries, found: [:], homeDirectory: locator.homeDirectory)
        }
        let home = surroundings.home
        // `${HOME}` is the only placeholder a binary path can use without a project.
        var programs: [String: String] = [:]
        for entry in entries {
            guard let name = entry.config.command?.first else { continue }
            let placeholders = surroundings.placeholders(
                language: entry.language,
                root: home,
                environment: locator.environment
            )
            programs[entry.language] = placeholders.expand(name)
        }
        let paths = (try? await machine.find(Array(Set(programs.values)))).map(\.programs) ?? [:]
        let found = programs.compactMapValues { paths[$0] }
        return LanguageServerScan(entries: entries, found: found, homeDirectory: home)
    }

    @concurrent
    package func createUserConfigIfMissing() async throws {
        let manager = FileManager.default
        let path = locator.userConfigPath
        guard !manager.fileExists(atPath: path) else { return }
        let folder = (path as NSString).deletingLastPathComponent
        try manager.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Self.emptyConfig.write(to: URL(filePath: path), options: .withoutOverwriting)
    }

    /// The user's file; a missing one is no overrides, a broken one is logged and skipped as the
    /// editor skips it.
    private func userConfig() -> LanguageServerConfigFile? {
        let path = locator.userConfigPath
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        do {
            return try LanguageServerConfigFile(data: data)
        } catch {
            Self.log.error("ignoring \(path, privacy: .private): \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
