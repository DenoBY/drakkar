import DrakkarModel
import Foundation

/// Reading a Claude Code plugin's files: `.claude-plugin/plugin.json`, `hooks.json`, `.mcp.json` and
/// `.lsp.json`.
extension FlowPluginContents {
    /// The `name` in a plugin's `plugin.json`.
    ///
    /// - Throws: `FlowPluginError.badManifest` when the file is not a JSON object with a name.
    package static func name(fromManifest data: Data) throws(FlowPluginError) -> String {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw .badManifest(syntaxProblem(error))
        }
        guard let object = parsed as? [String: Any] else {
            throw .badManifest("plugin.json is not a JSON object")
        }
        guard let name = (object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
        else { throw .badManifest("plugin.json has no name") }
        return name
    }

    /// Where `plugin.json` stops being JSON: `plugin.json: unexpected end of file around line 1,
    /// column 9`, so the user knows what to fix in it.
    private static func syntaxProblem(_ error: any Error) -> String {
        guard var detail = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String, !detail.isEmpty
        else { return "plugin.json is not a JSON object" }
        if detail.hasSuffix(".") { detail.removeLast() }
        return "plugin.json: " + detail.prefix(1).lowercased() + detail.dropFirst()
    }

    /// Where `plugin.json` puts one kind of component: nothing, inline JSON, or files in the plugin.
    package enum Reference: Sendable, Hashable {
        case none
        /// The component's JSON written into `plugin.json`.
        case inline(Data)
        /// Paths relative to the plugin's folder, such as `./config/hooks.json`.
        case files([String])
    }

    /// The files and folders `plugin.json` adds for `key` (`skills`, `commands`, `agents`), relative
    /// to the plugin as ``standardPath(_:)`` writes them, `""` for the plugin itself; `nil` when the
    /// value is not a path or a list of them, or names something out of the plugin.
    package static func componentPaths(_ key: String, inManifest data: Data) -> [String]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let value = object[key]
        else { return [] }
        guard let paths = (value as? [String]) ?? (value as? String).map({ [$0] }) else { return nil }
        var relative: [String] = []
        for path in paths {
            guard let standard = standardPath(path) else { return nil }
            relative.append(standard)
        }
        return relative
    }

    /// `path` inside a plugin without `.`, empty parts or a trailing `/`: `./Extra//a/./b/` is
    /// `Extra/a/b`, `.` is `""`; `nil` for a path that leaves the plugin (`/…`, `~…`, `..`).
    package static func standardPath(_ path: String) -> String? {
        let path = path.trimmingCharacters(in: .whitespaces)
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        guard !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    /// Where the manifest puts `key` (`hooks`, `mcpServers`, `lspServers`).
    package static func reference(_ key: String, inManifest data: Data) -> Reference {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let value = object[key]
        else { return .none }
        if let path = value as? String { return .files([path]) }
        if let paths = value as? [String] { return .files(paths) }
        if let inline = value as? [String: Any],
            let data = try? JSONSerialization.data(withJSONObject: inline, options: [.sortedKeys])
        {
            return .inline(data)
        }
        return .none
    }

    /// The hooks of a `hooks.json`, or of the `hooks` object of `plugin.json`, in a stable order.
    ///
    /// Both `{"hooks": {"Event": [...]}}` and the bare `{"Event": [...]}` are read. A `command` hook
    /// shows its command, `http` its URL, the others their type.
    package static func hooks(from data: Data) -> [FlowPluginHook] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let events = (object["hooks"] as? [String: Any]) ?? object
        var hooks: [FlowPluginHook] = []
        for event in events.keys.sorted() {
            guard let groups = events[event] as? [[String: Any]] else { continue }
            for group in groups {
                let matcher = group["matcher"] as? String ?? ""
                for handler in group["hooks"] as? [[String: Any]] ?? [] {
                    hooks.append(FlowPluginHook(event: event, matcher: matcher, handler: describe(handler)))
                }
            }
        }
        return hooks
    }

    /// The servers of an `.mcp.json` / `.lsp.json`, or of the matching object of `plugin.json`, by name.
    ///
    /// Both `{"mcpServers": {...}}` and the bare `{"name": {...}}` are read.
    package static func servers(from data: Data, kind: FlowPluginServer.Kind) -> [FlowPluginServer] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let wrapper = kind == .mcp ? "mcpServers" : "lspServers"
        let servers = (object[wrapper] as? [String: Any]) ?? object
        return servers.keys.sorted().compactMap { name in
            guard let server = servers[name] as? [String: Any] else { return nil }
            return FlowPluginServer(kind: kind, name: name, launch: launch(of: server))
        }
    }

    private static func describe(_ handler: [String: Any]) -> String {
        let type = handler["type"] as? String ?? "command"
        switch type {
        case "command": return handler["command"] as? String ?? "command"
        case "http": return "http \(handler["url"] as? String ?? "")"
        default: return type
        }
    }

    private static func launch(of server: [String: Any]) -> String {
        if let command = server["command"] as? String {
            let arguments = server["args"] as? [String] ?? []
            return ([command] + arguments).joined(separator: " ")
        }
        if let command = server["command"] as? [String] {
            return command.joined(separator: " ")
        }
        return server["url"] as? String ?? "?"
    }
}
