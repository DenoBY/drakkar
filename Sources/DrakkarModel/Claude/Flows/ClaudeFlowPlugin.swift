#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The Claude Code plugin Drakkar makes of a flow, and where a machine keeps the plugins of its agents: what the host
/// that builds them (`FlowPluginBuilder`), the window that names a project's folder before it is linked, and Export
/// share.
///
/// Layout under the plugins' root, `<data folder>/flow-plugins/claude/`, beside the folders of other agents' plugins:
///
///     built/<hash>/.claude-plugin/plugin.json      the plugin, always named `drakkar`
///     built/<hash>/skills/<name>/SKILL.md          skills and "when the task fits" rules
///     built/<hash>/skills/<name>/<path>            the other files of a skill's folder, as they are
///     built/<hash>/agents/<role>.md                roles
///     built/<hash>/hooks, scripts, checks          checks and hooks, when there are any (``ClaudeFlowHooks``)
///     projects/<key>/drakkar → built/<hash>        one symlink per project
///     projects/<key>/<plugin> → imported/<plugin>  the imported plugins its flow loads (this Mac's only)
///     imported/<plugin>@<hash>/                    the plugins imported on this Mac
///
/// A built folder is named by the hash of its files, which are read-only, and never changes: a session gets its real path, not
/// the project's symlink, and keeps the scripts its hooks call while the flow is changed and built again.
///
/// A session loads exactly one `drakkar` plugin, so skills are `/drakkar:<skill>` and roles `drakkar:<role>` whatever
/// the flow is called.
package enum ClaudeFlowPlugin {
    /// Name of the folder of every agent's plugins in a data folder.
    package static let folderName = "flow-plugins"
    /// Name of every plugin built from a flow, and of the symlink in a project's folder.
    package static let pluginName = "drakkar"
    /// The tools of a read-only role: reading and searching, no Bash and no edits.
    package static let readOnlyTools = "Read, Grep, Glob, WebFetch, WebSearch"
    /// The words Claude Code keeps for its own skills and agents, which no name in a plugin starts with.
    package static let reservedNames = ["claude", "anthropic"]
    /// The longest readable part of a project's folder name.
    static let keyNameLength = 32

    // MARK: - Paths

    /// Returns the folder of Claude Code's plugins, built and imported, in a data folder.
    ///
    /// - Parameter folder: The data folder: Drakkar's Application Support folder on a Mac, `support/` of the machine on
    ///   a server.
    /// - Returns: `<folder>/flow-plugins/claude/`.
    package static func root(in folder: URL) -> URL {
        folder.appending(path: folderName, directoryHint: .isDirectory)
            .appending(path: AgentKind.claude.rawValue, directoryHint: .isDirectory)
    }

    /// The folder the agent loads the plugins from in the project at `project`, under the plugins' root `root`.
    ///
    /// - Parameters:
    ///   - project: The project's root.
    ///   - root: The plugins' root (``root(in:)``).
    ///   - name: Makes the readable part of the folder's name from the project's folder name (``projectKey(for:name:)``).
    /// - Returns: `<root>/projects/<key>/`, which may not exist yet.
    package static func projectFolder(
        forProject project: URL,
        in root: URL,
        name: (String) -> String = Self.plainName(of:)
    ) -> URL {
        root.appending(path: "projects", directoryHint: .isDirectory)
            .appending(path: projectKey(for: project, name: name), directoryHint: .isDirectory)
    }

    /// A stable folder name for the project at `root`: its folder name, readable, and a hash of the whole path, so
    /// two projects named alike never share one.
    ///
    /// - Parameters:
    ///   - root: The project's root.
    ///   - name: Makes the readable part from the project's folder name: a slug, at most 32 characters of it kept. The
    ///     app's transliterates any script (`FlowSlug.make`, which needs ICU); ``plainName(of:)`` keeps ASCII only.
    /// - Returns: `<name>-<12 hex of the SHA-256 of the path>`.
    package static func projectKey(for root: URL, name: (String) -> String = Self.plainName(of:)) -> String {
        let path = PathKey.standard(root)
        let digest = SHA256Digest.hex(of: Data(path.utf8)).prefix(12)
        return "\(name(root.lastPathComponent).prefix(keyNameLength))-\(digest)"
    }

    /// The readable part of a project's folder name without ICU: its ASCII letters and digits lowercased, every run of
    /// anything else one `-`, Claude Code's reserved words dropped from its start, `project` when nothing is left.
    ///
    /// The same as the app's for a name in ASCII; a name in another script reads `project`, its folder still told
    /// apart by the hash.
    package static func plainName(of folder: String) -> String {
        var slug = ""
        for scalar in folder.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                slug.unicodeScalars.append(scalar)
            } else if ("A"..."Z").contains(scalar), let lower = Unicode.Scalar(scalar.value + 32) {
                slug.unicodeScalars.append(lower)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug += "-"
            }
        }
        slug = trimmed(slug)
        while let word = reservedNames.first(where: { slug == $0 || slug.hasPrefix("\($0)-") }) {
            slug = trimmed(String(slug.dropFirst(word.count)))
        }
        slug = trimmed(String(slug.prefix(48)))
        return slug.isEmpty ? "project" : slug
    }

    private static func trimmed(_ slug: String) -> String {
        slug.trimming(ScalarSet(charactersIn: "-"))
    }

    // MARK: - Contents

    /// A file of a built or exported plugin.
    package struct PluginFile: Sendable, Hashable {
        package var data: Data
        package var executable: Bool

        package init(data: Data, executable: Bool = false) {
            self.data = data
            self.executable = executable
        }
    }

    /// The files of the plugin of `flow`, by path inside the plugin folder.
    ///
    /// Disabled lines are left out. A skill and a "when the task fits" rule are both skills; when two would share a
    /// folder, the first in the flow's order wins.
    ///
    /// - Parameter flow: The flow to build.
    /// - Returns: Relative paths and their text, without the files of its hooks and skill folders.
    package static func files(of flow: Flow) -> [String: String] {
        var files = [".claude-plugin/plugin.json": manifest(of: flow)]
        var skills: Set<String> = []
        for line in flow.lines where line.enabled {
            switch line.kind {
            case .skill(let skill):
                guard skills.insert(skill.name).inserted else { continue }
                files["skills/\(skill.name)/SKILL.md"] = skillFile(name: skill.name, when: skill.when, body: skill.body)
            case .ruleWhenFits(let when, let text):
                guard skills.insert(line.id).inserted else { continue }
                files["skills/\(line.id)/SKILL.md"] = skillFile(name: line.id, when: when, body: text)
            case .role(let role):
                files["agents/\(line.id).md"] = agentFile(name: line.id, role: role)
            case .rule, .roleDone, .messageCommand, .toolCheck, .finishCheck, .rawHook, .plugin:
                // Rules reach the session through SessionStart; the rest are hooks.
                continue
            }
        }
        return files
    }

    /// Every file of the plugin Drakkar builds of `flow`, its hooks and skill folders too, by path inside the plugin.
    package static func allFiles(of flow: Flow, log: DrakkarLog? = nil) -> [String: PluginFile] {
        files(of: flow).mapValues { PluginFile(data: Data($0.utf8)) }
            .merging(ClaudeFlowHooks.built.files(of: flow, log: log)) { text, _ in text }
            .merging(skillFiles(of: flow)) { text, _ in text }
    }

    /// The name of the folder `files` are built into: the start of the SHA-256 of their paths, execute bits and bytes.
    package static func buildName(of files: [String: PluginFile]) -> String {
        var bytes = Data()
        for (path, file) in files.sorted(by: { $0.key < $1.key }) {
            bytes +=
                Data("\(path.utf8.count):\(path):\(file.executable ? "x" : "-"):\(file.data.count):".utf8) + file.data
        }
        return String(SHA256Digest.hex(of: bytes).prefix(32))
    }

    /// The files next to `SKILL.md` of the skills ``files(of:)`` writes, as they are: `skills/<name>/<path>`.
    ///
    /// They are the files the line's approval covers, read with the snapshot, never the folder as it is now; symlinks
    /// were skipped when the folder was read.
    package static func skillFiles(of flow: Flow) -> [String: PluginFile] {
        var files: [String: PluginFile] = [:]
        var skills: Set<String> = []
        for line in flow.lines where line.enabled {
            switch line.kind {
            case .skill(let skill):
                guard skills.insert(skill.name).inserted else { continue }
                for file in skill.files where FlowSkillFile.isSafe(file.path) {
                    files["skills/\(skill.name)/\(file.path)"] = PluginFile(
                        data: file.data,
                        executable: file.executable
                    )
                }
            case .ruleWhenFits:
                skills.insert(line.id)
            default:
                continue
            }
        }
        return files
    }

    /// `plugin.json`: the fixed name, so a session's skills and roles never change prefix.
    package static func manifest(of flow: Flow) -> String {
        let manifest = PluginManifest(
            name: pluginName,
            version: "1.0.0",
            description: "Rules, skills and roles of the Drakkar flow \u{201C}\(flow.name)\u{201D}.",
            author: .init(name: "Drakkar")
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Only strings: encoding cannot fail.
        let data = (try? encoder.encode(manifest)) ?? Data()
        return (String(bytes: data, encoding: .utf8) ?? "{}") + "\n"
    }

    /// A skill's `SKILL.md`: its name and when to use it in the frontmatter, then its text.
    package static func skillFile(name: String, when: String, body: String) -> String {
        frontmatter([("name", name), ("description", yamlString(when))]) + text(body)
    }

    /// A subagent: "same as main" inherits the model, "read only" allows only the reading tools, and "can edit" sets
    /// no `tools`, so it gets every tool a subagent may have.
    package static func agentFile(name: String, role: FlowRole) -> String {
        let model =
            switch role.model {
            case .sameAsMain: "inherit"
            case .opus: "opus"
            case .sonnet: "sonnet"
            case .haiku: "haiku"
            }
        var fields = [("name", name), ("description", yamlString(role.callItFor)), ("model", model)]
        if role.access == .readOnly {
            fields.append(("tools", readOnlyTools))
        }
        return frontmatter(fields) + text(role.instructions)
    }

    private static func frontmatter(_ fields: [(String, String)]) -> String {
        "---\n" + fields.map { "\($0.0): \($0.1)\n" }.joined() + "---\n"
    }

    private static func text(_ body: String) -> String {
        body.isEmpty ? "" : "\n\(body)\n"
    }

    /// `value` as one line in YAML double quotes, each line break a space; a JSON string is one.
    package static func yamlString(_ value: String) -> String {
        let lines = value.unicodeScalars.split(omittingEmptySubsequences: false) { ScalarSet.newlines.contains($0) }
        return JSONText.quoted(lines.map { String(String.UnicodeScalarView($0)) }.joined(separator: " "))
    }

    private struct PluginManifest: Encodable {
        struct Author: Encodable {
            let name: String
        }

        let name: String
        let version: String
        let description: String
        let author: Author
    }
}
