import CryptoKit
import DrakkarCore
import Foundation
import os

/// A project for ``FlowPlugins/sync(flows:projects:)``: its folder should point at `flow`.
package struct FlowPluginProject: Sendable, Hashable {
    /// The project's root folder.
    package var root: URL
    /// Slug of the flow claude follows there; `nil` when there is none, which empties its folder.
    package var flow: String?
    /// Imported plugins the flow loads besides its own, allowed and without a clash of names.
    package var plugins: [FlowPluginLink]

    package init(root: URL, flow: String?, plugins: [FlowPluginLink] = []) {
        self.root = root
        self.flow = flow
        self.plugins = plugins
    }
}

/// An imported plugin linked into a project's plugin folder next to `drakkar`.
package struct FlowPluginLink: Sendable, Hashable {
    /// The link's name in the project's folder.
    package var name: String
    /// The plugin's folder.
    package var folder: URL

    package init(name: String, folder: URL) {
        self.name = name
        self.folder = folder
    }
}

/// The flows built into Claude Code plugins, and the folder each project passes to `--plugin-dir`.
package protocol FlowPlugins: Sendable {
    /// Returns the folder `claude` gets with `--plugin-dir` in the project at `root`.
    ///
    /// - Parameter root: The project's root, symlinks resolved, so one project always has one folder.
    /// - Returns: The folder, which may not exist yet.
    nonisolated func projectFolder(forProject root: URL) -> URL

    /// Builds every flow, drops the plugins of flows that are gone and points each project at its flow.
    ///
    /// A project whose flow is `nil`, missing or could not be built loses its folder, so nothing
    /// passes a folder with no plugin in it.
    ///
    /// - Parameters:
    ///   - flows: Every flow.
    ///   - projects: The projects to link.
    /// - Returns: The roots of the projects whose folder now points at their flow.
    func sync(flows: [Flow], projects: [FlowPluginProject]) async -> Set<URL>

    /// Sets the hook server the flows' checks post to, for the builds that follow.
    ///
    /// The port changes on every launch, so plugins built before this have no checks; sync again after it.
    func useHookEndpoint(_ endpoint: HookEndpoint) async
}

/// Builds each flow into a Claude Code plugin and gives each project a folder that `--plugin-dir` loads.
///
/// Layout under `<AppSupport>/flow-plugins/`:
///
///     built/<flow>/.claude-plugin/plugin.json      the plugin, always named `drakkar`
///     built/<flow>/skills/<name>/SKILL.md          skills and "when the task fits" rules
///     built/<flow>/skills/<name>/<path>            the other files of a skill's folder, as they are
///     built/<flow>/agents/<role>.md                roles
///     built/<flow>/hooks/hooks.json                checks and hooks, from `hooks`, when there are any
///     projects/<key>/drakkar → built/<flow>        one symlink per project
///     projects/<key>/<plugin> → imported/<plugin>  the imported plugins its flow loads
///
/// A session loads exactly one `drakkar` plugin, so skills are `/drakkar:<skill>` and roles
/// `drakkar:<role>` whatever the flow is called. A project's folder never moves: `claude` gets the same
/// `--plugin-dir` for its whole life, a change of flow swaps the symlink, a change in the flow rebuilds
/// the folder it points at. Both are replaced in one `rename`, so a starting `claude` never reads half
/// a plugin.
package actor FlowPluginWriter: FlowPlugins {
    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

    /// Name of the folder in the Application Support folder.
    package static let folderName = "flow-plugins"
    /// Name of every plugin built from a flow, and of the symlink in a project's folder.
    package static let pluginName = "drakkar"
    /// The tools of a read-only role: reading and searching, no Bash and no edits.
    package static let readOnlyTools = "Read, Grep, Glob, WebFetch, WebSearch"

    private let builtRoot: URL
    private let projectsRoot: URL
    private let hooks: @Sendable (Flow, HookEndpoint) -> String?
    /// The running hook server the checks post to; until it is known plugins get no hooks.
    private var endpoint: HookEndpoint?

    /// Creates a writer; nothing is written until a build, a link or a sync.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - hooks: The text of `hooks/hooks.json` for a flow and the hook server, `nil` for none.
    package init(
        folder: AppSupportFolder,
        hooks: @escaping @Sendable (Flow, HookEndpoint) -> String? = FlowHooks.json(for:endpoint:)
    ) {
        let root = folder.url.appending(path: Self.folderName, directoryHint: .isDirectory)
        builtRoot = root.appending(path: "built", directoryHint: .isDirectory)
        projectsRoot = root.appending(path: "projects", directoryHint: .isDirectory)
        self.hooks = hooks
    }

    package func useHookEndpoint(_ endpoint: HookEndpoint) {
        self.endpoint = endpoint
    }

    // MARK: - Paths

    nonisolated package func projectFolder(forProject root: URL) -> URL {
        projectsRoot.appending(path: Self.projectKey(for: root), directoryHint: .isDirectory)
    }

    /// The folder `flow` is built into.
    nonisolated package func builtFolder(of flow: String) -> URL {
        builtRoot.appending(path: flow, directoryHint: .isDirectory)
    }

    /// A stable folder name for the project at `root`: its folder name, readable, and a hash of the
    /// whole path, so two projects named alike never share one.
    nonisolated static func projectKey(for root: URL) -> String {
        var path = root.standardizedFileURL.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let name = FlowSlug.make(from: root.lastPathComponent, fallback: "project")
        return "\(name.prefix(32))-\(digest)"
    }

    // MARK: - Writing

    @discardableResult
    package func sync(flows: [Flow], projects: [FlowPluginProject]) -> Set<URL> {
        var built: Set<String> = []
        for flow in flows {
            do {
                try build(flow)
                built.insert(flow.slug)
            } catch {
                Self.log.error("Building the plugin of a flow failed: \(String(describing: error), privacy: .private)")
            }
        }
        removeBuilt(except: Set(flows.map(\.slug)))
        var linked: Set<URL> = []
        for project in projects {
            guard let flow = project.flow, built.contains(flow) else {
                unlink(project.root)
                continue
            }
            do {
                try link(project.root, to: flow)
                linkPlugins(project.plugins, into: project.root)
                linked.insert(project.root)
            } catch {
                Self.log.error("Linking a project's flow failed: \(String(describing: error), privacy: .private)")
                // A link left behind would point at a flow the project no longer follows.
                unlink(project.root)
            }
        }
        return linked
    }

    /// Removes the folder of the project at `root`, so a shell's `claude` gets no `--plugin-dir` for it.
    ///
    /// The folder holds only symlinks: `drakkar` and the imported plugins. Anything else in it stays,
    /// and so does the folder.
    package func unlink(_ root: URL) {
        let folder = projectFolder(forProject: root)
        removeLinks(in: folder, except: [])
        // rmdir(2) removes only an empty folder.
        rmdir(folder.path(percentEncoded: false))
    }

    /// Links each of `plugins` into the folder of the project at `root` next to `drakkar` and removes
    /// links to plugins the flow no longer loads.
    ///
    /// A plugin named `drakkar`, or like one before it, is refused: claude would load only one of
    /// them. The page tells the user why such a plugin does not load.
    private func linkPlugins(_ plugins: [FlowPluginLink], into root: URL) {
        let folder = projectFolder(forProject: root)
        var kept: Set<String> = [Self.pluginName]
        for plugin in plugins {
            guard FlowSlug.isValid(plugin.name), kept.insert(plugin.name).inserted else {
                Self.log.error("An imported plugin's name clashes; it is not linked")
                continue
            }
            do {
                try replaceLink(folder.appending(path: plugin.name), with: plugin.folder.path(percentEncoded: false))
            } catch {
                kept.remove(plugin.name)
                Self.log.error("Linking an imported plugin failed: \(String(describing: error), privacy: .private)")
            }
        }
        removeLinks(in: folder, except: kept)
    }

    /// Removes the symlinks in `folder` but those named in `kept`; other files stay.
    private func removeLinks(in folder: URL, except kept: Set<String>) {
        let fileManager = FileManager.default
        let items = (try? fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for item in items where !kept.contains(item) {
            let path = folder.appending(path: item).path(percentEncoded: false)
            if (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil {
                try? fileManager.removeItem(atPath: path)
            }
        }
    }

    /// Writes the plugin of `flow` into ``builtFolder(of:)``, unless it is there already as it would be.
    ///
    /// - Returns: The plugin's folder.
    /// - Throws: `PersistenceError.writeFailed`.
    @discardableResult
    package func build(_ flow: Flow) throws(PersistenceError) -> URL {
        let target = builtFolder(of: flow.slug)
        let files = Self.allFiles(of: flow, hooks: endpoint.flatMap { hooks(flow, $0) })
        if Self.read(target) == files {
            return target
        }
        let staging = builtRoot.appending(path: ".\(flow.slug).\(UUID().uuidString).tmp", directoryHint: .isDirectory)
        do {
            try Self.write(files, into: staging)
            try Self.replace(target, with: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw .writeFailed(path: target.path(percentEncoded: false), reason: error.localizedDescription)
        }
        return target
    }

    /// Points the folder of the project at `root` at the built plugin of `flow`.
    ///
    /// - Returns: The project's folder.
    /// - Throws: `PersistenceError.writeFailed`.
    @discardableResult
    package func link(_ root: URL, to flow: String) throws(PersistenceError) -> URL {
        let folder = projectFolder(forProject: root)
        try replaceLink(
            folder.appending(path: Self.pluginName, directoryHint: .notDirectory),
            with: builtFolder(of: flow).path(percentEncoded: false)
        )
        return folder
    }

    /// Points the symlink `link` at `destination` in one `rename`, creating its folder when needed.
    private func replaceLink(_ link: URL, with destination: String) throws(PersistenceError) {
        let fileManager = FileManager.default
        if (try? fileManager.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false))) == destination {
            return
        }
        let folder = link.deletingLastPathComponent()
        let temporary = folder.appending(path: ".\(link.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try fileManager.createSymbolicLink(
                atPath: temporary.path(percentEncoded: false),
                withDestinationPath: destination
            )
            // rename(2) replaces the old symlink itself, never what it points at.
            guard rename(temporary.path(percentEncoded: false), link.path(percentEncoded: false)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw .writeFailed(path: link.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }

    /// Removes built plugins whose flow is gone, and folders a crash left half written.
    private func removeBuilt(except flows: Set<String>) {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: builtRoot.path(percentEncoded: false))) ?? []
        for item in items where !flows.contains(item) {
            try? FileManager.default.removeItem(at: builtRoot.appending(path: item))
        }
    }

    /// Puts `staging` in place of `target` in one step; the old folder goes with `staging`.
    private static func replace(_ target: URL, with staging: URL) throws {
        let from = staging.path(percentEncoded: false)
        let to = target.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: to) {
            guard renamex_np(from, to, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try? FileManager.default.removeItem(at: staging)
        } else {
            guard rename(from, to) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    /// A file of a built or exported plugin.
    package struct PluginFile: Sendable, Hashable {
        package var data: Data
        package var executable: Bool

        package init(data: Data, executable: Bool = false) {
            self.data = data
            self.executable = executable
        }
    }

    /// Writes `files` under `folder`, executable ones with `rwxr-xr-x`.
    ///
    /// - Throws: The file system's error.
    package static func write(_ files: [String: PluginFile], into folder: URL) throws {
        let manager = FileManager.default
        for (path, file) in files {
            let url = folder.appending(path: path, directoryHint: .notDirectory)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: url)
            if file.executable {
                try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
            }
        }
    }

    /// Every file under `folder` by its relative path, `nil` when the folder cannot be read.
    private static func read(_ folder: URL) -> [String: PluginFile]? {
        let base = folder.path(percentEncoded: false)
        guard let enumerator = FileManager.default.enumerator(atPath: base) else { return nil }
        var files: [String: PluginFile] = [:]
        while let path = enumerator.nextObject() as? String {
            let full = folder.appending(path: path).path(percentEncoded: false)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: full, isDirectory: &isFolder) else { return nil }
            if isFolder.boolValue { continue }
            guard let data = FileManager.default.contents(atPath: full) else { return nil }
            let permissions = (enumerator.fileAttributes?[.posixPermissions] as? Int) ?? 0
            files[path] = PluginFile(data: data, executable: permissions & 0o111 != 0)
        }
        return files
    }

    // MARK: - Contents

    /// The files of the plugin of `flow`, by path inside the plugin folder.
    ///
    /// Disabled lines are left out. A skill and a "when the task fits" rule are both skills; when two
    /// would share a folder, the first in the flow's order wins.
    ///
    /// - Parameters:
    ///   - flow: The flow to build.
    ///   - hooks: The text of `hooks/hooks.json`, `nil` to write none.
    /// - Returns: Relative paths and their text.
    package static func files(of flow: Flow, hooks: String?) -> [String: String] {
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
        if let hooks {
            files["hooks/hooks.json"] = hooks
        }
        return files
    }

    /// The files of the plugin of `flow` with the files of its skill folders, by path inside the plugin.
    package static func allFiles(of flow: Flow, hooks: String?) -> [String: PluginFile] {
        let text = files(of: flow, hooks: hooks).mapValues { PluginFile(data: Data($0.utf8)) }
        return text.merging(skillFiles(of: flow)) { text, _ in text }
    }

    /// The files next to `SKILL.md` of the skills ``files(of:hooks:)`` writes, as they are:
    /// `skills/<name>/<path>`.
    ///
    /// They are the files the line's approval covers, read with the snapshot, never the folder as it
    /// is now; symlinks were skipped when the folder was read.
    package static func skillFiles(of flow: Flow) -> [String: PluginFile] {
        var files: [String: PluginFile] = [:]
        var skills: Set<String> = []
        for line in flow.lines where line.enabled {
            switch line.kind {
            case .skill(let skill):
                guard skills.insert(skill.name).inserted else { continue }
                for file in skill.files where FlowSkillFolder.isSafe(file.path) {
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
    static func manifest(of flow: Flow) -> String {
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

    static func skillFile(name: String, when: String, body: String) -> String {
        frontmatter([("name", name), ("description", yamlString(when))]) + text(body)
    }

    /// A subagent: "same as main" inherits the model, "read only" allows only the reading tools, and
    /// "can edit" sets no `tools`, so it gets every tool a subagent may have.
    static func agentFile(name: String, role: FlowRole) -> String {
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

    /// `value` as one line in YAML double quotes; a JSON string is one.
    static func yamlString(_ value: String) -> String {
        let line = value.components(separatedBy: .newlines).joined(separator: " ")
        return quoted(line)
    }

    private static func quoted(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // A string always encodes.
        return (try? encoder.encode(value)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "\"\""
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
