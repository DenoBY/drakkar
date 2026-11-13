import DrakkarModel
import Foundation

/// The files of a run without a terminal, in its `filesFolder`, as ``ClaudeHeadlessFileContents`` lays them out.
struct ClaudeHeadlessFiles: Sendable, Hashable {
    /// The file for `--mcp-config`.
    let mcpConfig: URL
    /// The folder for `--plugin-dir`, `nil` when there are no skills.
    let plugin: URL?

    /// Writes the files of `request`.
    ///
    /// - Parameters:
    ///   - request: What the agent gets.
    ///   - place: The folders of `request`.
    /// - Throws: ``AgentHeadlessRefusal``.
    init(writing request: AgentHeadlessRequest, place: ClaudeHeadlessPlace) throws(AgentHeadlessRefusal) {
        try self.init(servers: request.mcpServers, automation: place.folder, files: place.files)
    }

    /// Writes the files of a session in a terminal.
    ///
    /// - Parameter session: What the session gets.
    /// - Throws: ``AgentHeadlessRefusal``.
    init(writing session: AgentSessionRequest) throws(AgentHeadlessRefusal) {
        try self.init(
            servers: session.mcpServers,
            automation: FilePaths.realPath(of: session.folder),
            files: FilePaths.realPath(of: session.filesFolder)
        )
    }

    private init(servers: [AgentMCPServer], automation: String, files: String) throws(AgentHeadlessRefusal) {
        let folder = URL(filePath: files, directoryHint: .isDirectory)
        mcpConfig = folder.appending(path: ClaudeHeadlessFileContents.mcpConfigName, directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try JSONFile.write(
                try ClaudeHeadlessFileContents.mcpConfigJSON(for: servers),
                to: mcpConfig,
                permissions: 0o600
            )
        } catch {
            throw AgentHeadlessRefusal(
                cause: .filesNotWritten,
                description: "The run's files could not be written: \(Self.reason(of: error))"
            )
        }
        let skills = URL(filePath: automation, directoryHint: .isDirectory)
            .appending(path: AgentHeadlessRequest.skillsFolderName, directoryHint: .isDirectory)
        plugin = try Self.buildPlugin(from: skills, in: folder)
    }

    /// Why writing failed, in words for the person.
    private static func reason(of error: any Error) -> String {
        (error as? MCPServerNameClash)?.description ?? error.localizedDescription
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
            try JSONFile.write(try ClaudeHeadlessFileContents.manifestJSON(), to: manifest)
        } catch let refusal as AgentHeadlessRefusal {
            throw refusal
        } catch {
            throw AgentHeadlessRefusal(
                cause: .filesNotWritten,
                description: "The skills could not be copied: \(error.localizedDescription)"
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
            let type = try fileManager.attributesOfItem(atPath: item.path(percentEncoded: false))[.type]
            switch type as? FileAttributeType {
            case .typeDirectory?:
                try fileManager.createDirectory(at: copy, withIntermediateDirectories: false)
                try copyFolder(item, to: copy)
            case .typeRegular?:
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
