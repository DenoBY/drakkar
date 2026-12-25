#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The Claude Code plugin Drakkar makes of a flow, and where a machine keeps the plugins of its agents: what the host
/// that builds them (`FlowPluginBuilder`) and the window that names a project's folder before it is linked share.
///
/// Layout under the plugins' root, `<data folder>/flow-plugins/claude/`, beside the folders of other agents' plugins:
///
///     built/<hash>/.claude-plugin/plugin.json      the plugin, always named `drakkar`
///     built/<hash>/skills/<name>/                  a skill's folder as it is in the flow
///     built/<hash>/agents/<name>.md                a subagent's file as it is
///     built/<hash>/hooks/<name>/                   a hook's folder as it is
///     built/<hash>/hooks/hooks.json                the `hooks` of every `hook.json` together
///     projects/<key>/drakkar → built/<hash>        one symlink per project
///
/// A built folder is named by the hash of its files, which are read-only, and never changes: a session gets its real path, not
/// the project's symlink, and keeps the scripts its hooks call while the flow is changed and built again. Claude Code runs
/// the hooks itself, Drakkar takes no part.
///
/// A session loads exactly one `drakkar` plugin, so skills are `/drakkar:<skill>` and subagents `drakkar:<name>` whatever
/// the flow is called.
package enum ClaudeFlowPlugin {
    /// Name of the folder of every agent's plugins in a data folder.
    package static let folderName = "flow-plugins"
    /// Name of every plugin built from a flow, and of the symlink in a project's folder.
    package static let pluginName = "drakkar"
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

    /// A file of a built plugin.
    package struct PluginFile: Sendable, Hashable {
        package var data: Data
        package var executable: Bool

        package init(data: Data, executable: Bool = false) {
            self.data = data
            self.executable = executable
        }
    }

    /// The files of the plugin of `flow`, by path inside the plugin folder: those of its lines that are on and that Claude
    /// Code loads (``Flow/working(for:)``), byte for byte, and its hooks together.
    ///
    /// They are the files the lines' approvals cover, read with the snapshot, never the folder as it is now. Rules reach
    /// the session through SessionStart.
    ///
    /// - Parameters:
    ///   - flow: The flow, with the lines that may not run already disabled.
    ///   - log: Where a hook left out is told.
    /// - Returns: The files, by path inside the plugin folder.
    package static func files(of flow: Flow, log: DrakkarLog? = nil) -> [String: PluginFile] {
        var files = [".claude-plugin/plugin.json": text(manifest(of: flow))]
        var hooks: [String: JSONValue] = [:]
        var events: [String: [JSONValue]] = [:]
        for line in flow.working(for: .claude) where line.kind != .rule {
            if line.kind == .hook {
                do throws(FlowFileError) {
                    let (own, other) = try FlowFile.hooks(in: line.text)
                    for (event, groups) in own { events[event, default: []] += groups.arrayValue ?? [groups] }
                    hooks.merge(other) { first, _ in first }
                } catch {
                    log?.error("A flow's hook is left out: its hook.json does not read")
                    continue
                }
            }
            let folder = line.kind.folder
            guard let main = line.kind.mainFile else {
                files["\(folder)/\(line.place.mainFileName)"] = text(line.text)
                continue
            }
            files["\(folder)/\(line.place.name)/\(main)"] = text(line.text)
            for file in line.files where FlowLineFile.isSafe(file.path, besides: main) {
                files["\(folder)/\(line.place.name)/\(file.path)"] = PluginFile(
                    data: file.data,
                    executable: file.executable
                )
            }
        }
        if !events.isEmpty {
            hooks["description"] = .string("Hooks of the Drakkar flow \u{201C}\(flow.name)\u{201D}.")
            hooks["hooks"] = .object(events.mapValues(JSONValue.array))
            files["hooks/hooks.json"] = text(json(.object(hooks)))
        }
        return files
    }

    private static func text(_ text: String) -> PluginFile {
        PluginFile(data: Data(text.utf8))
    }

    private static func json(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Plain values: encoding cannot fail.
        return (String(bytes: (try? encoder.encode(value)) ?? Data(), encoding: .utf8) ?? "{}") + "\n"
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

    /// `plugin.json`: the fixed name, so a session's skills and subagents never change prefix.
    private static func manifest(of flow: Flow) -> String {
        json([
            "name": .string(pluginName),
            "version": "1.0.0",
            "description": .string("Skills, subagents and hooks of the Drakkar flow \u{201C}\(flow.name)\u{201D}."),
            "author": ["name": "Drakkar"],
        ])
    }
}
