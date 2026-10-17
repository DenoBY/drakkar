import Foundation

/// What a Claude Code plugin imported into a flow holds, as Settings › Flows lists it and asks Allow for.
///
/// Skills, agents and commands only add text claude reads. Hooks, `bin/` programs and MCP or LSP
/// servers run on this Mac, so a plugin with any of them waits for the user's Allow before Drakkar
/// links it into a project.
package struct FlowPluginContents: Sendable, Hashable {
    /// The plugin's `name` in `.claude-plugin/plugin.json`: claude's prefix for its skills and agents.
    package var name: String
    /// Skills, `commands/` files included: Claude Code treats commands as skills.
    package var skills: [FlowPluginItem]
    package var agents: [FlowPluginItem]
    package var hooks: [FlowPluginHook]
    /// Files under `bin/`, by path inside it.
    package var binFiles: [String]
    package var servers: [FlowPluginServer]
    /// Skills, commands and agents that run commands as they load (`` !`cmd` ``) or whose header
    /// runs or allows something (`allowed-tools`, `hooks`…), as `path: what`; also a `plugin.json`
    /// that adds them in a way Drakkar does not read.
    package var runningFiles: [String]

    package init(
        name: String,
        skills: [FlowPluginItem] = [],
        agents: [FlowPluginItem] = [],
        hooks: [FlowPluginHook] = [],
        binFiles: [String] = [],
        servers: [FlowPluginServer] = [],
        runningFiles: [String] = []
    ) {
        self.name = name
        self.skills = skills
        self.agents = agents
        self.hooks = hooks
        self.binFiles = binFiles
        self.servers = servers
        self.runningFiles = runningFiles
    }

    /// Contents with only so many skills and agents, named `skill-1`, `agent-1` and on, without descriptions.
    package init(
        name: String,
        skills: Int,
        agents: Int = 0,
        hooks: [FlowPluginHook] = [],
        binFiles: [String] = [],
        servers: [FlowPluginServer] = [],
        runningFiles: [String] = []
    ) {
        self.init(
            name: name,
            skills: (0..<skills).map { FlowPluginItem(name: "skill-\($0 + 1)") },
            agents: (0..<agents).map { FlowPluginItem(name: "agent-\($0 + 1)") },
            hooks: hooks,
            binFiles: binFiles,
            servers: servers,
            runningFiles: runningFiles
        )
    }

    /// What `runningFiles` says after the path of a link out of the copy.
    package static let linkOutNote = "a link out of the plugin; Allow or Update copies what it leads to in"

    /// The contents without the notes on links out of the copy: what a copy with them copied in holds.
    package var withoutLinkNotes: FlowPluginContents {
        var contents = self
        contents.runningFiles.removeAll { $0.hasSuffix(": " + Self.linkOutNote) }
        return contents
    }

    /// Whether the plugin runs anything on this Mac, and so waits for the user's Allow.
    package var needsAllow: Bool {
        !hooks.isEmpty || !binFiles.isEmpty || !servers.isEmpty || !runningFiles.isEmpty
    }

    /// What a skill, command or agent file runs by itself, `nil` for plain text: a header key that
    /// runs or allows something (`allowed-tools`, `hooks`, `mcpServers`, `permissionMode`) or that
    /// Drakkar does not know, or the first `` !`command` `` (or ` ```! ` block) Claude Code runs as it
    /// loads the file.
    package static func runs(markdown text: String) -> String? {
        let (header, body) = Frontmatter.split(text)
        if let tools = header.value("allowed-tools") { return "allowed-tools: \(tools)" }
        guard header.isPlain else { return "a header Drakkar cannot read" }
        // Hooks and servers are nested YAML Drakkar does not read; the key alone says it runs.
        if let key = header.keys.first(where: runningHeaderKeys.contains) { return "\(key) in its header" }
        if let key = header.keys.first(where: { !quietHeaderKeys.contains($0) }) { return "unknown header key \(key)" }
        return runs(body: body)
    }

    /// Header keys that run or allow something by themselves.
    private static let runningHeaderKeys: Set<String> = ["allowed-tools", "hooks", "mcpServers", "permissionMode"]

    /// Header keys of skills, commands and agents that only describe the file or what claude may do
    /// when it asks as usual; any other key, a new one included, asks Allow.
    private static let quietHeaderKeys: Set<String> = [
        "name", "description", "when_to_use", "argument-hint", "arguments", "disable-model-invocation",
        "user-invocable", "model", "effort", "context", "agent", "paths", "shell", "license", "version",
        "metadata", "compatibility", "tools", "disallowedTools", "maxTurns", "skills", "memory", "background",
        "isolation", "color", "initialPrompt", "author", "tags", "category", "title", "keywords", "globs",
        "homepage", "repository",
    ]

    /// The first `` !`command` `` (or ` ```! ` block) in the text below a header, `nil` for none.
    package static func runs(body: String) -> String? {
        loadCommand(in: body).map { "runs \($0)" }
    }

    /// Every command a text runs as Claude Code loads it, in order: each ` ```! ` block whole, as
    /// written, then each `` !`command` `` outside those blocks.
    package static func loadCommands(in body: String) -> [String] {
        var blocks: [String] = []
        var block: [String]?
        var rest: [String] = []
        for line in body.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if block == nil, trimmed.hasPrefix("```!") {
                block = [line]
            } else if block != nil {
                block?.append(line)
                if trimmed == "```" {
                    blocks.append(block?.joined(separator: "\n") ?? "")
                    block = nil
                }
            } else {
                rest.append(line)
            }
        }
        // An unclosed block runs to the end of the text.
        if let block { blocks.append(block.joined(separator: "\n")) }
        var inline: [String] = []
        var text = Substring(rest.joined(separator: "\n"))
        while let start = text.range(of: "!`") {
            let after = text[start.upperBound...]
            let command = after.prefix { $0 != "`" && $0 != "\n" }
            if !command.trimmingCharacters(in: .whitespaces).isEmpty { inline.append("!`\(command)`") }
            text = after.dropFirst(command.count)
        }
        return blocks + inline
    }

    /// The first command a text runs as Claude Code loads it: `` !`git status` `` or `a ```! block`.
    package static func loadCommand(in body: String) -> String? {
        if let start = body.range(of: "!`") {
            let rest = body[start.upperBound...]
            let command = rest.prefix { $0 != "`" && $0 != "\n" }
            return "!`\(command)`"
        }
        if body.contains("```!") { return "a ```! block" }
        return nil
    }

    /// The short note of its line, such as `4 skills, 1 agent, hooks`.
    package var detail: String {
        var parts: [String] = []
        if !skills.isEmpty { parts.append(Self.count(skills.count, "skill")) }
        if !agents.isEmpty { parts.append(Self.count(agents.count, "agent")) }
        if !hooks.isEmpty { parts.append("hooks") }
        if servers.contains(where: { $0.kind == .mcp }) { parts.append("MCP") }
        if servers.contains(where: { $0.kind == .lsp }) { parts.append("LSP") }
        if !binFiles.isEmpty { parts.append("bin") }
        if !runningFiles.isEmpty { parts.append("runs commands") }
        return parts.isEmpty ? "nothing claude loads" : parts.joined(separator: ", ")
    }

    /// What runs, one item per line, for the Allow question: hook events with their commands, `bin/`
    /// files, servers with how they start.
    package var runsText: String {
        var lines: [String] = []
        for hook in hooks {
            let matcher = hook.matcher.isEmpty ? "" : " (\(hook.matcher))"
            lines.append("Hook \(hook.event)\(matcher): \(hook.handler)")
        }
        for file in binFiles {
            lines.append("bin/\(file)")
        }
        for server in servers {
            lines.append("\(server.kind == .mcp ? "MCP" : "LSP") server \(server.name): \(server.launch)")
        }
        lines += runningFiles
        return lines.joined(separator: "\n")
    }

    private static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }

    // MARK: - Reading plugin files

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

/// A skill, command or agent of an imported plugin, as its header names and describes it.
package struct FlowPluginItem: Sendable, Hashable {
    package var name: String
    /// The `description`, on one line; empty when the file has none.
    package var description: String

    package init(name: String, description: String = "") {
        self.name = name
        self.description = description
    }

    /// The item a skill, command or agent file describes: its `name`, or `fallback` without one.
    ///
    /// - Parameters:
    ///   - text: The file's text.
    ///   - fallback: The name claude uses when the header has none: the skill's folder, the
    ///     command's or agent's file without `.md`.
    package init(markdown text: String, fallback: String) {
        let (header, _) = Frontmatter.split(text)
        self.init(
            name: header.value("name") ?? fallback,
            description: ClaudeHomeItem.oneLine(header.value("description") ?? "")
        )
    }
}

/// A hook of an imported plugin.
package struct FlowPluginHook: Sendable, Hashable {
    package var event: String
    package var matcher: String
    /// The command, the URL of an `http` hook, or the type of another hook.
    package var handler: String

    package init(event: String, matcher: String, handler: String) {
        self.event = event
        self.matcher = matcher
        self.handler = handler
    }
}

/// An MCP or LSP server an imported plugin starts.
package struct FlowPluginServer: Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        case mcp, lsp
    }

    package var kind: Kind
    package var name: String
    /// The command with its arguments, or the URL of a remote server.
    package var launch: String

    package init(kind: Kind, name: String, launch: String) {
        self.kind = kind
        self.name = name
        self.launch = launch
    }
}

/// Where an imported plugin came from.
package enum FlowPluginSource: Sendable, Hashable, Codable {
    /// A folder on this Mac, by path.
    case folder(String)
    /// A git repository, by the URL it is cloned from.
    case git(String)

    private enum CodingKeys: String, CodingKey {
        case folder, git
    }

    /// `{"git": "<url>"}` or `{"folder": "<path>"}`.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let url = try container.decodeIfPresent(String.self, forKey: .git) {
            self = .git(url)
        } else {
            self = .folder(try container.decode(String.self, forKey: .folder))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .folder(let path): try container.encode(path, forKey: .folder)
        case .git(let url): try container.encode(url, forKey: .git)
        }
    }

    /// `path` as the page shows it: `~` for the home folder `home`, no trailing slash.
    package static func shown(_ path: String, home: String) -> String {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        return trimmed.hasPrefix(home + "/") ? "~" + trimmed.dropFirst(home.count) : trimmed
    }

    /// The Source field of its line: `git · github.com/acme/claude-conventions`, `folder · ~/x`.
    package func text(home: String) -> String {
        switch self {
        case .folder(let path):
            return "folder · \(Self.shown(path, home: home))"
        case .git(let url):
            var shown = url
            for prefix in ["https://", "http://", "ssh://", "git@"] where shown.hasPrefix(prefix) {
                shown.removeFirst(prefix.count)
            }
            if shown.hasSuffix(".git") { shown.removeLast(4) }
            return "git · \(shown.replacingOccurrences(of: ":", with: "/"))"
        }
    }

    /// The URL to clone for what the user typed: a URL as it is, `owner/repo` on GitHub.
    ///
    /// Only `https://`, `http://`, `ssh://`, `file://` and `git@host:path` are taken, so nothing that
    /// reads as an option or another transport reaches `git clone`.
    ///
    /// - Returns: The URL, `nil` when the text is neither.
    package static func gitURL(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if ["https://", "http://", "ssh://", "file://"].contains(where: text.hasPrefix) {
            return text
        }
        if text.hasPrefix("git@"), text.contains(":") {
            return text
        }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard parts.count == 2,
            parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasPrefix("-") }),
            parts.allSatisfy({ $0.unicodeScalars.allSatisfy(allowed.contains) })
        else { return nil }
        let repository = parts[1].hasSuffix(".git") ? String(parts[1]) : "\(parts[1]).git"
        return "https://github.com/\(parts[0])/\(repository)"
    }
}

/// Why importing, updating, linking or exporting a plugin failed, in words for the page.
package enum FlowPluginError: Error, Sendable, Hashable {
    case noManifest
    case badManifest(String)
    /// The plugin is named like the flow's own plugin.
    case reservedName(String)
    /// Another plugin with this folder name came from elsewhere.
    case nameTaken(name: String, source: String)
    /// Another plugin of the flow has this name.
    case nameClash(String)
    case badGitSource
    case cloneFailed(String)
    /// Update on a plugin that came from a folder.
    case notFromGit
    case notImported(String)
    /// What runs changed after it was shown.
    case changedSince
    /// A symlink in the plugin, by path, leads to nothing, around in a loop, or out of a plugin
    /// from git.
    case linksOut(String)
    /// A plugin from git holds more files or megabytes than these.
    case tooBig(files: Int, megabytes: Int)
    /// What the links out of a plugin from a folder lead to holds more files or megabytes than these.
    case linksTooBig(files: Int, megabytes: Int)
    case exportExists(String)
    case writeFailed(String)

    /// The sentence the page shows.
    package var message: String {
        switch self {
        case .noManifest: "No .claude-plugin/plugin.json in that folder."
        case .badManifest(let reason): "Not a Claude plugin: \(reason)."
        case .reservedName(let name): "A plugin named “\(name)” can’t load next to the flow’s own drakkar plugin."
        case .nameTaken(let name, let source): "A plugin named “\(name)” is imported already, from \(source)."
        case .nameClash(let name): "Another plugin in this flow is named “\(name)”."
        case .badGitSource: "Use a repository URL or owner/repo."
        case .cloneFailed(let reason): "Couldn’t get it from git: \(reason)"
        case .notFromGit: "It came from a folder; import it again to update."
        case .notImported(let name): "“\(name)” is not imported on this Mac."
        case .changedSince: "It changed since it was shown; look at it again."
        case .linksOut(let path):
            "Not imported: the link \(path) leads nowhere, around in a loop, or out of a plugin from git."
        case .tooBig(let files, let megabytes):
            "Not imported: it holds over \(files) files or \(megabytes) MB."
        case .linksTooBig(let files, let megabytes):
            "Not imported: what its links lead to holds over \(files) files or \(megabytes) MB."
        case .exportExists(let path): "\(path) is there already; pick another name."
        case .writeFailed(let reason): "Couldn’t write it: \(reason)"
        }
    }
}
