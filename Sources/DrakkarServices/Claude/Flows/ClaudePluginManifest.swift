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

    /// One place `plugin.json` puts a component's JSON.
    package enum Reference: Sendable, Hashable {
        /// The component's JSON written into `plugin.json`.
        case inline(Data)
        /// A path relative to the plugin's folder, such as `./config/hooks.json`, or a URL.
        case file(String)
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

    /// Where the manifest puts `key` (`hooks`, `mcpServers`, `lspServers`): a path or an object, or a
    /// list mixing them; `[]` without the key, `nil` for a value written in any other way.
    package static func references(_ key: String, inManifest data: Data) -> [Reference]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let value = object[key]
        else { return [] }
        var references: [Reference] = []
        for item in (value as? [Any]) ?? [value] {
            if let path = item as? String {
                references.append(.file(path))
            } else if let inline = item as? [String: Any],
                let data = try? JSONSerialization.data(withJSONObject: inline, options: [.sortedKeys])
            {
                references.append(.inline(data))
            } else {
                return nil
            }
        }
        return references
    }

    /// The hooks of a `hooks.json`, or of a `hooks` object of `plugin.json`, in a stable order, and
    /// the keys there Drakkar does not read, `""` for all of it.
    ///
    /// Both `{"hooks": {"Event": [...]}}` and the bare `{"Event": [...]}` are read. A `command` hook
    /// shows its command, `http` its URL, the others their type. Anything else, such as the
    /// `modules` of a mod, may run code too, so it is unread rather than skipped.
    package static func hooks(from data: Data) -> (hooks: [FlowPluginHook], unread: [String]) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ([], [""]) }
        var events = object
        var unread: [String] = []
        if let wrapped = object["hooks"] {
            guard let wrapped = wrapped as? [String: Any] else { return ([], ["hooks"]) }
            events = wrapped
            unread = object.keys.filter { $0 != "hooks" && !isDescription($0, in: object) }
        }
        var hooks: [FlowPluginHook] = []
        for event in events.keys.sorted() where !isDescription(event, in: events) {
            guard let groups = events[event] as? [[String: Any]] else {
                unread.append(event)
                continue
            }
            for group in groups {
                guard let handlers = group["hooks"] as? [[String: Any]] else {
                    unread.append(event)
                    continue
                }
                let matcher = group["matcher"] as? String ?? ""
                for handler in handlers {
                    hooks.append(FlowPluginHook(event: event, matcher: matcher, handler: describe(handler)))
                }
            }
        }
        return (hooks, Array(Set(unread)).sorted())
    }

    /// The servers of an `.mcp.json` / `.lsp.json`, or of the matching object of `plugin.json`, by
    /// name, and the keys there Drakkar does not read, `""` for all of it.
    ///
    /// Both `{"mcpServers": {...}}` and the bare `{"name": {...}}` are read.
    package static func servers(from data: Data, kind: FlowPluginServer.Kind)
        -> (servers: [FlowPluginServer], unread: [String])
    {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ([], [""]) }
        let wrapper = kind == .mcp ? "mcpServers" : "lspServers"
        var servers = object
        var unread: [String] = []
        if let wrapped = object[wrapper] {
            guard let wrapped = wrapped as? [String: Any] else { return ([], [wrapper]) }
            servers = wrapped
            unread = object.keys.filter { $0 != wrapper }.sorted()
        }
        var found: [FlowPluginServer] = []
        for name in servers.keys.sorted() {
            guard let server = servers[name] as? [String: Any] else {
                unread.append(name)
                continue
            }
            found.append(FlowPluginServer(kind: kind, name: name, launch: launch(of: server)))
        }
        return (found, unread)
    }

    /// Whether `key` of `object` is a text that only describes the file.
    private static func isDescription(_ key: String, in object: [String: Any]) -> Bool {
        key == "description" && object[key] is String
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
