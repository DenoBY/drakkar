#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a plugin imported into a flow holds, as Settings › Flows lists it and asks Allow for.
///
/// The agent's adapter reads it from the plugin's files. Skills and agents only add text the agent
/// reads. Hooks, programs and MCP or LSP servers run on this Mac, and so may files the adapter finds
/// running something as they load, so a plugin with any of them waits for the user's Allow before
/// Drakkar links it into a project.
package struct FlowPluginContents: Sendable, Hashable {
    /// The plugin's name in its manifest: the agent's prefix for its skills and agents.
    package var name: String
    /// Skills, with whatever else the agent treats as skills.
    package var skills: [FlowPluginItem]
    package var agents: [FlowPluginItem]
    package var hooks: [FlowPluginHook]
    /// Programs the plugin puts within the agent's reach, by path inside the plugin, such as `bin/tool`.
    package var programs: [String]
    package var servers: [FlowPluginServer]
    /// Files that run or allow something by themselves as the agent loads them, as `path: what`; also
    /// a manifest that adds files in a way Drakkar does not read, and links out of the copy.
    package var runningFiles: [String]

    package init(
        name: String,
        skills: [FlowPluginItem] = [],
        agents: [FlowPluginItem] = [],
        hooks: [FlowPluginHook] = [],
        programs: [String] = [],
        servers: [FlowPluginServer] = [],
        runningFiles: [String] = []
    ) {
        self.name = name
        self.skills = skills
        self.agents = agents
        self.hooks = hooks
        self.programs = programs
        self.servers = servers
        self.runningFiles = runningFiles
    }

    /// Contents with only so many skills and agents, named `skill-1`, `agent-1` and on, without descriptions.
    package init(
        name: String,
        skills: Int,
        agents: Int = 0,
        hooks: [FlowPluginHook] = [],
        programs: [String] = [],
        servers: [FlowPluginServer] = [],
        runningFiles: [String] = []
    ) {
        self.init(
            name: name,
            skills: (0..<skills).map { FlowPluginItem(name: "skill-\($0 + 1)") },
            agents: (0..<agents).map { FlowPluginItem(name: "agent-\($0 + 1)") },
            hooks: hooks,
            programs: programs,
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
        !hooks.isEmpty || !programs.isEmpty || !servers.isEmpty || !runningFiles.isEmpty
    }

    /// Returns the short note of its line, such as `4 skills, 1 agent, hooks`, for the plugin of `agent`.
    package func detail(agent: AgentKind) -> String {
        var parts: [String] = []
        if !skills.isEmpty { parts.append(Self.count(skills.count, "skill")) }
        if !agents.isEmpty { parts.append(Self.count(agents.count, "agent")) }
        if !hooks.isEmpty { parts.append("hooks") }
        if servers.contains(where: { $0.kind == .mcp }) { parts.append("MCP") }
        if servers.contains(where: { $0.kind == .lsp }) { parts.append("LSP") }
        if !programs.isEmpty { parts.append("bin") }
        if !runningFiles.isEmpty { parts.append("runs commands") }
        return parts.isEmpty ? "nothing \(agent.name) loads" : parts.joined(separator: ", ")
    }

    /// What runs, one item per line, for the Allow question: hook events with their commands,
    /// programs, servers with how they start, then the files that run something.
    package var runsText: String {
        var lines: [String] = []
        for hook in hooks {
            let matcher = hook.matcher.isEmpty ? "" : " (\(hook.matcher))"
            lines.append("Hook \(hook.event)\(matcher): \(hook.handler)")
        }
        lines += programs
        for server in servers {
            lines.append("\(server.kind == .mcp ? "MCP" : "LSP") server \(server.name): \(server.launch)")
        }
        lines += runningFiles
        return lines.joined(separator: "\n")
    }

    private static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }
}

/// A skill or agent of an imported plugin, as its file names and describes it.
package struct FlowPluginItem: Sendable, Hashable {
    package var name: String
    /// The description, on one line; empty when the file has none.
    package var description: String

    package init(name: String, description: String = "") {
        self.name = name
        self.description = description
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

    /// The Source field of its line: `git · github.com/acme/conventions`, `folder · ~/x`.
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
            return "git · \(shown.replacing(":", with: "/"))"
        }
    }

    /// The URL to clone for what the user typed: a URL as it is, `owner/repo` on GitHub.
    ///
    /// Only `https://`, `http://`, `ssh://`, `file://` and `git@host:path` are taken, so nothing that
    /// reads as an option or another transport reaches `git clone`.
    ///
    /// - Returns: The URL, `nil` when the text is neither.
    package static func gitURL(from input: String) -> String? {
        let text = input.trimming(.whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if ["https://", "http://", "ssh://", "file://"].contains(where: text.hasPrefix) {
            return text
        }
        if text.hasPrefix("git@"), text.contains(":") {
            return text
        }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = ScalarSet.alphanumerics.union(ScalarSet(charactersIn: "-_."))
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

    // One sentence per case keeps the texts side by side.
    // swiftlint:disable cyclomatic_complexity
    /// Returns the sentence the page shows, in the words of `dialect`, the agent's whose plugins these are.
    package func message(dialect: any FlowDialect) -> String {
        switch self {
        case .noManifest: "No \(dialect.pluginManifest) in that folder."
        case .badManifest(let reason): "Not a \(dialect.pluginKind): \(reason)."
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
    // swiftlint:enable cyclomatic_complexity
}
