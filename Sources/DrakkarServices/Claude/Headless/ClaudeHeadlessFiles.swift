import DrakkarModel
import Foundation

/// The files of a run without a terminal, in its `filesFolder`.
///
///     <filesFolder>/mcp.json                                 the MCP config, owner-only
///     <filesFolder>/automation/.claude-plugin/plugin.json    the plugin of the skills
///     <filesFolder>/automation/skills/<name>/...             a copy of the automation's `skills/`
///
/// The plugin holds a copy of `skills/` and nothing else, so that `hooks/`, `.mcp.json` or `agents/` beside it
/// never load as parts of a plugin.
struct ClaudeHeadlessFiles: Sendable, Hashable {
    /// The name of the plugin and its folder: `claude` names the skills `automation:<name>`.
    static let pluginName = "automation"
    private static let mcpConfigName = "mcp.json"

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
        mcpConfig = folder.appending(path: Self.mcpConfigName, directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try JSONFile.write(try Self.mcpConfigJSON(for: servers), to: mcpConfig, permissions: 0o600)
        } catch {
            throw AgentHeadlessRefusal(
                cause: .filesNotWritten,
                description: "The run's files could not be written: \(error.localizedDescription)"
            )
        }
        let skills = URL(filePath: automation, directoryHint: .isDirectory)
            .appending(path: AgentHeadlessRequest.skillsFolderName, directoryHint: .isDirectory)
        plugin = try Self.buildPlugin(from: skills, in: folder)
    }

    /// Returns `servers` in the format `--mcp-config` reads, each named as its tools' names spell it.
    ///
    /// - Throws: ``MCPServerNameClash`` for two servers spelled alike, which one entry can't hold; `EncodingError`
    ///   from `JSONEncoder`.
    static func mcpConfigJSON(for servers: [AgentMCPServer]) throws -> Data {
        var block: [String: JSONValue] = [:]
        var names: [String: String] = [:]
        for server in servers {
            let key = ClaudeHeadlessCommand.mcpNamePart(server.name)
            if let other = names[key] { throw MCPServerNameClash(names: [other, server.name], spelled: key) }
            names[key] = server.name
            block[key] = entry(of: server.transport)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(JSONValue.object(["mcpServers": .object(block)]))
    }

    private static func entry(of transport: AgentMCPServer.Transport) -> JSONValue {
        func strings(_ map: [String: String]) -> JSONValue { .object(map.mapValues(JSONValue.string)) }
        switch transport {
        case .stdio(let server):
            return .object([
                "type": .string("stdio"),
                "command": .string(server.command),
                "args": .array(server.args.map(JSONValue.string)),
                "env": strings(server.env),
            ])
        case .http(let server):
            return .object([
                "type": .string("http"),
                "url": .string(server.url),
                "headers": strings(server.headers),
            ])
        }
    }

    /// Copies `skills` into a new plugin in `folder`.
    ///
    /// - Returns: The plugin's folder, `nil` when `skills` is missing or empty.
    private static func buildPlugin(from skills: URL, in folder: URL) throws(AgentHeadlessRefusal) -> URL? {
        let fileManager = FileManager.default
        let listing = try? fileManager.contentsOfDirectory(atPath: skills.path(percentEncoded: false))
        guard let listing, !listing.isEmpty else { return nil }
        let plugin = folder.appending(path: pluginName, directoryHint: .isDirectory)
        do {
            let target = plugin.appending(path: AgentHeadlessRequest.skillsFolderName, directoryHint: .isDirectory)
            try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
            try copyFolder(skills, to: target)
            let manifest = plugin.appending(path: ".claude-plugin/plugin.json", directoryHint: .notDirectory)
            try JSONFile.write(try manifestJSON(), to: manifest)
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

    private static func manifestJSON() throws -> Data {
        try JSONEncoder().encode(
            JSONValue.object([
                "name": .string(pluginName),
                "version": .string("1.0.0"),
                "description": .string("The skills of one automation."),
                "author": .object(["name": .string("Drakkar")]),
            ])
        )
    }
}

/// Two servers `claude` would know by one name: one entry of `--mcp-config` can't hold both.
struct MCPServerNameClash: LocalizedError {
    var names: [String]
    var spelled: String

    var errorDescription: String? {
        "\(names.joined(separator: " and ")) are both \(spelled) for claude: rename one of them."
    }
}
