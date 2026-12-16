import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The files of a run without a terminal, written in its files folder as ``ClaudeHeadlessFileContents`` lays them
/// out.
package struct ClaudeRunFiles {
    /// The path for `--mcp-config`.
    package let mcpConfig: String
    /// The path for `--plugin-dir`, `nil` when there are no skills.
    package let plugin: String?

    /// Writes the files of a run.
    ///
    /// - Parameters:
    ///   - servers: The run's MCP servers.
    ///   - automation: The automation's folder at its real path, whose `skills/` the plugin copies.
    ///   - files: The run's files folder at its real path.
    /// - Throws: ``AgentHeadlessRefusal``.
    package init(servers: [AgentMCPServer], automation: String, files: String) throws(AgentHeadlessRefusal) {
        let folder = URL(filePath: files, directoryHint: .isDirectory)
        let config = folder.appending(path: ClaudeHeadlessFileContents.mcpConfigName, directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try Self.store(try ClaudeHeadlessFileContents.mcpConfigJSON(for: servers), to: config, mode: 0o600)
        } catch {
            throw AgentHeadlessRefusal(
                cause: .filesNotWritten,
                description: "The run's files could not be written: \(Self.reason(of: error))"
            )
        }
        mcpConfig = Self.plainPath(of: config)
        let skills = URL(filePath: automation, directoryHint: .isDirectory)
            .appending(path: AgentHeadlessRequest.skillsFolderName, directoryHint: .isDirectory)
        plugin = try Self.buildPlugin(from: skills, in: folder).map(Self.plainPath(of:))
    }

    /// Writes the run's settings `text` beside its MCP config, 0600: it holds a proxy's password.
    ///
    /// - Parameters:
    ///   - text: The settings, as ``ClaudeHeadlessSettings`` writes them.
    ///   - files: The run's files folder at its real path.
    /// - Returns: The path for `--settings`.
    /// - Throws: ``AgentHeadlessRefusal``.
    package static func writeSettings(_ text: String, in files: String) throws(AgentHeadlessRefusal) -> String {
        let file = URL(filePath: files, directoryHint: .isDirectory)
            .appending(path: settingsName, directoryHint: .notDirectory)
        do {
            try store(Data(text.utf8), to: file, mode: 0o600)
        } catch {
            throw AgentHeadlessRefusal(
                cause: .filesNotWritten,
                description: "The run's files could not be written: \(Self.reason(of: error))"
            )
        }
        return plainPath(of: file)
    }

    /// The name of the run's settings file, when it has one.
    package static let settingsName = "settings.json"

    /// Why writing failed, in words for the person.
    private static func reason(of error: any Error) -> String {
        switch error {
        case let clash as MCPServerNameClash: clash.description
        default: ErrorText.of(error)
        }
    }

    /// Replaces `file` with `data` through ``AtomicFile``, making its folder when needed.
    private static func store(_ data: Data, to file: URL, mode: mode_t?) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AtomicFile.write(data, to: file, mode: mode)
    }

    /// The path without a trailing slash, as `claude` is given it.
    private static func plainPath(of url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Copies `skills` into a new plugin in `folder`.
    ///
    /// - Returns: The plugin's folder, `nil` when `skills` is missing or empty.
    private static func buildPlugin(from skills: URL, in folder: URL) throws(AgentHeadlessRefusal) -> URL? {
        let fileManager = FileManager.default
        let listing = try? fileManager.contentsOfDirectory(atPath: skills.path(percentEncoded: false))
        guard let listing, !listing.isEmpty else { return nil }
        let plugin = folder.appending(path: ClaudeHeadlessFileContents.pluginName, directoryHint: .isDirectory)
        do {
            let target = plugin.appending(path: AgentHeadlessRequest.skillsFolderName, directoryHint: .isDirectory)
            try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
            try copyFolder(skills, to: target)
            let manifest = plugin.appending(path: ClaudeHeadlessFileContents.manifestPath, directoryHint: .notDirectory)
            try store(try ClaudeHeadlessFileContents.manifestJSON(), to: manifest, mode: nil)
        } catch let refusal as AgentHeadlessRefusal {
            throw refusal
        } catch {
            throw AgentHeadlessRefusal(
                cause: .filesNotWritten,
                description: "The skills could not be copied: \(reason(of: error))"
            )
        }
        return plugin
    }

    /// Copies a folder of plain files and folders; anything else is refused and never followed.
    private static func copyFolder(_ source: URL, to target: URL) throws {
        let fileManager = FileManager.default
        for name in try fileManager.contentsOfDirectory(atPath: source.path(percentEncoded: false)) {
            let item = source.appending(path: name)
            let copy = target.appending(path: name)
            var info = stat()
            guard lstat(item.path(percentEncoded: false), &info) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                try fileManager.createDirectory(at: copy, withIntermediateDirectories: false)
                try copyFolder(item, to: copy)
            case S_IFREG:
                try fileManager.copyItem(at: item, to: copy)
            default:
                throw AgentHeadlessRefusal(
                    cause: .unusableSkills,
                    description: "A skill's folder may hold only files and folders: \(name) is neither."
                )
            }
        }
    }
}
