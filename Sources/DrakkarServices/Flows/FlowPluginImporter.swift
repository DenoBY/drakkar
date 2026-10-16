import CryptoKit
import DrakkarCore
import Foundation
import os

/// The plugins imported into flows, the agents and skills of `~/.claude`, and Export.
package protocol FlowPluginImports: Sendable {
    /// The folder of the imported plugin `slug`.
    nonisolated func folder(of slug: String) -> URL

    /// Every imported plugin, read from disk.
    func imported() async -> [ImportedFlowPlugin]

    /// Copies the plugin in `folder` to a hidden staging folder and reads what it holds.
    ///
    /// - Throws: `FlowPluginError`.
    func stage(folder: URL) async throws(FlowPluginError) -> FlowPluginStage

    /// Clones the plugin at `input` (a URL or `owner/repo`) to a hidden staging folder.
    ///
    /// - Throws: `FlowPluginError`.
    func stage(git input: String) async throws(FlowPluginError) -> FlowPluginStage

    /// Clones the imported plugin `slug` again from its repository.
    ///
    /// - Throws: `FlowPluginError.notFromGit` for a plugin from a folder.
    func stageUpdate(of slug: String) async throws(FlowPluginError) -> FlowPluginStage

    /// Puts a staged plugin in its place, replacing an earlier copy.
    ///
    /// - Parameters:
    ///   - stage: The staged plugin as it was shown.
    ///   - allowing: The user's Allow of what it runs, as shown.
    /// - Returns: The plugin; without Allow, one that runs something waits for it, unless the user
    ///   allowed exactly this before.
    /// - Throws: `FlowPluginError`; `changedSince` when the staged files no longer match.
    func commit(_ stage: FlowPluginStage, allowing: Bool) async throws(FlowPluginError) -> ImportedFlowPlugin

    /// Deletes a staged plugin.
    func discard(_ stage: FlowPluginStage) async

    /// Allows what the imported plugin `slug` runs, if it still runs what `shownKey` stands for.
    ///
    /// - Throws: `FlowPluginError.changedSince`, `notImported`, `writeFailed`.
    func allow(_ slug: String, as shownKey: String) async throws(FlowPluginError)

    /// Deletes the imported plugin `slug`.
    func remove(_ slug: String) async

    /// The agents, skills and commands of `~/.claude`, read only.
    func claudeHomeItems() async -> [ClaudeHomeItem]

    /// Writes `flow` as a standalone Claude Code plugin into the new folder `folder`.
    ///
    /// - Parameters:
    ///   - flow: The flow, lines waiting for Allow already off.
    ///   - imported: The imported plugins, named in its README.
    ///   - folder: A folder that does not exist yet.
    /// - Throws: `FlowPluginError.exportExists`, `writeFailed`.
    func export(_ flow: Flow, imported: [ImportedFlowPlugin], to folder: URL) async throws(FlowPluginError)
}

/// Imported plugins under `<AppSupport>/flow-plugins/imported/<slug>/`, their sources in
/// `flow-plugins/imported.json`, Allows in `<AppSupport>/flow-plugin-approvals.json`.
///
/// A copy never has `.git`. The Allow key is the SHA-256 of every file of the copy but Markdown
/// (paths and bytes): hooks, `bin/`, server configs, scripts and `plugin.json`, so a changed command
/// or script asks again while new skill text does not. Nothing in `~/.claude` is written.
package actor FlowPluginImporter: FlowPluginImports {
    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

    /// The folder of imported plugins inside `flow-plugins/`.
    package static let folderName = "imported"
    /// The approvals file of imported plugins in the Application Support folder.
    package static let approvalsName = "flow-plugin-approvals.json"
    private static let stagePrefix = ".stage-"
    /// A file of `~/.claude` larger than this is skipped.
    private static let readLimit = 1 << 20

    private let root: URL
    private let sourcesFile: URL
    private let support: AppSupportFolder
    private let git: any GitClient
    private let claudeHome: URL
    private var approvals: FlowApprovals?
    private var sources: [String: FlowPluginSource]?
    private var cleaned = false

    /// Creates the importer; nothing is read or written until asked.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - git: Clones plugins from git.
    ///   - claudeHome: Claude Code's folder, `~/.claude`, read only.
    package init(folder: AppSupportFolder, git: any GitClient, claudeHome: URL) {
        let plugins = folder.url.appending(path: FlowPluginWriter.folderName, directoryHint: .isDirectory)
        root = plugins.appending(path: Self.folderName, directoryHint: .isDirectory)
        sourcesFile = plugins.appending(path: "imported.json", directoryHint: .notDirectory)
        support = folder
        self.git = git
        self.claudeHome = claudeHome
    }

    nonisolated package func folder(of slug: String) -> URL {
        root.appending(path: slug, directoryHint: .isDirectory)
    }

    // MARK: - Imported

    package func imported() -> [ImportedFlowPlugin] {
        removeStaleStages()
        return loadedSources().keys.sorted().compactMap { slug in
            guard let source = loadedSources()[slug] else { return nil }
            return try? plugin(slug, source: source)
        }
    }

    private func plugin(_ slug: String, source: FlowPluginSource) throws(FlowPluginError) -> ImportedFlowPlugin {
        let folder = folder(of: slug)
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
            throw .notImported(slug)
        }
        let contents = try Self.contents(of: folder)
        let key = contents.needsAllow ? Self.allowKey(of: folder) : nil
        return ImportedFlowPlugin(
            slug: slug,
            source: source,
            contents: contents,
            allowKey: key,
            isAllowed: key.map { loadedApprovals().keys.contains($0) } ?? true
        )
    }

    // MARK: - Staging

    package func stage(folder source: URL) throws(FlowPluginError) -> FlowPluginStage {
        let manifest = source.appending(path: ".claude-plugin/plugin.json", directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: manifest.path(percentEncoded: false)) else { throw .noManifest }
        let staging = try newStage()
        do {
            try FileManager.default.copyItem(at: source, to: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw .writeFailed(error.localizedDescription)
        }
        var path = source.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return try finish(staging, source: .folder(path), slug: nil)
    }

    package func stage(git input: String) async throws(FlowPluginError) -> FlowPluginStage {
        guard let url = FlowPluginSource.gitURL(from: input) else { throw .badGitSource }
        return try await clone(url, slug: nil)
    }

    package func stageUpdate(of slug: String) async throws(FlowPluginError) -> FlowPluginStage {
        guard let source = loadedSources()[slug] else { throw .notImported(slug) }
        guard case .git(let url) = source else { throw .notFromGit }
        return try await clone(url, slug: slug)
    }

    private func clone(_ url: String, slug: String?) async throws(FlowPluginError) -> FlowPluginStage {
        let staging = try newStage()
        do {
            try await git.clone(url, into: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw .cloneFailed(Self.reason(error))
        }
        let manifest = staging.appending(path: ".claude-plugin/plugin.json", directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: manifest.path(percentEncoded: false)) else {
            try? FileManager.default.removeItem(at: staging)
            throw .noManifest
        }
        return try finish(staging, source: .git(url), slug: slug)
    }

    private func newStage() throws(FlowPluginError) -> URL {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            throw .writeFailed(error.localizedDescription)
        }
        return root.appending(path: Self.stagePrefix + UUID().uuidString, directoryHint: .isDirectory)
    }

    /// Reads a staged copy: drops `.git`, checks the name, works out its folder and Allow key.
    private func finish(_ staging: URL, source: FlowPluginSource, slug fixed: String?) throws(FlowPluginError)
        -> FlowPluginStage
    {
        try? FileManager.default.removeItem(at: staging.appending(path: ".git", directoryHint: .isDirectory))
        do {
            let contents = try Self.contents(of: staging)
            let slug = fixed ?? FlowSlug.make(from: contents.name, fallback: "plugin")
            if slug == FlowPluginWriter.pluginName || contents.name.lowercased() == FlowPluginWriter.pluginName {
                throw FlowPluginError.reservedName(contents.name)
            }
            if fixed == nil, let existing = loadedSources()[slug], existing != source {
                throw FlowPluginError.nameTaken(name: contents.name, source: existing.text(home: Self.home))
            }
            return FlowPluginStage(
                id: staging.lastPathComponent,
                slug: slug,
                source: source,
                contents: contents,
                allowKey: contents.needsAllow ? Self.allowKey(of: staging) : nil
            )
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error as? FlowPluginError ?? .writeFailed(error.localizedDescription)
        }
    }

    package func commit(_ stage: FlowPluginStage, allowing: Bool) throws(FlowPluginError) -> ImportedFlowPlugin {
        let staging = root.appending(path: stage.id, directoryHint: .isDirectory)
        guard stage.id.hasPrefix(Self.stagePrefix),
            FileManager.default.fileExists(atPath: staging.path(percentEncoded: false))
        else { throw .changedSince }
        let key = stage.contents.needsAllow ? Self.allowKey(of: staging) : nil
        guard key == stage.allowKey else { throw .changedSince }
        do {
            try Self.replace(folder(of: stage.slug), with: staging)
        } catch {
            throw .writeFailed(error.localizedDescription)
        }
        var updated = loadedSources()
        updated[stage.slug] = stage.source
        try save(updated)
        if allowing, let key {
            try approve(key)
        }
        return try plugin(stage.slug, source: stage.source)
    }

    package func discard(_ stage: FlowPluginStage) {
        guard stage.id.hasPrefix(Self.stagePrefix) else { return }
        try? FileManager.default.removeItem(at: root.appending(path: stage.id, directoryHint: .isDirectory))
    }

    package func allow(_ slug: String, as shownKey: String) throws(FlowPluginError) {
        guard let source = loadedSources()[slug] else { throw .notImported(slug) }
        let current = try plugin(slug, source: source)
        guard current.allowKey == shownKey else { throw .changedSince }
        try approve(shownKey)
    }

    package func remove(_ slug: String) {
        try? FileManager.default.removeItem(at: folder(of: slug))
        var updated = loadedSources()
        guard updated.removeValue(forKey: slug) != nil else { return }
        do {
            try save(updated)
        } catch {
            Self.log.error("Forgetting an imported plugin failed: \(error.message, privacy: .private)")
        }
    }

    // MARK: - Files

    private func loadedSources() -> [String: FlowPluginSource] {
        if let sources { return sources }
        var read: [String: FlowPluginSource] = [:]
        do {
            if let data = try JSONFile.read(sourcesFile) {
                read = try JSONDecoder().decode(StoredSources.self, from: data).plugins
            }
        } catch {
            Self.log.error("Unreadable list of imported plugins: \(String(describing: error), privacy: .private)")
        }
        sources = read
        return read
    }

    private func save(_ updated: [String: FlowPluginSource]) throws(FlowPluginError) {
        do {
            try JSONFile.write(JSONFile.encode(StoredSources(plugins: updated), for: sourcesFile), to: sourcesFile)
        } catch {
            throw .writeFailed(Self.reason(error))
        }
        sources = updated
    }

    private func loadedApprovals() -> FlowApprovals {
        if let approvals { return approvals }
        let read = FlowApprovals.read(folder: support, name: Self.approvalsName)
        approvals = read
        return read
    }

    private func approve(_ key: String) throws(FlowPluginError) {
        var updated = loadedApprovals()
        do {
            try updated.approve(key)
        } catch {
            throw .writeFailed(Self.reason(error))
        }
        approvals = updated
    }

    /// Removes staging folders a crash or a closed question left behind, once per launch.
    private func removeStaleStages() {
        guard !cleaned else { return }
        cleaned = true
        let items = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        for item in items where item.hasPrefix(Self.stagePrefix) {
            try? FileManager.default.removeItem(at: root.appending(path: item, directoryHint: .isDirectory))
        }
    }

    private struct StoredSources: Codable {
        /// Missing in a file written by hand.
        var version: Int? = 1
        var plugins: [String: FlowPluginSource]
    }

    // MARK: - Reading a plugin

    /// What the plugin in `folder` holds.
    ///
    /// - Throws: `FlowPluginError.noManifest`, `badManifest`.
    package static func contents(of folder: URL) throws(FlowPluginError) -> FlowPluginContents {
        guard let manifest = data(folder, ".claude-plugin/plugin.json") else { throw .noManifest }
        var contents = FlowPluginContents(name: try FlowPluginContents.name(fromManifest: manifest))
        let skills = entries(folder, "skills").filter {
            data(folder, "skills/\($0)/SKILL.md") != nil
        }
        contents.skills = skills.count + markdownFiles(in: folder.appending(path: "commands")).count
        contents.agents = entries(folder, "agents").filter { $0.hasSuffix(".md") }.count
        for hooks in componentFiles("hooks", manifest: manifest, folder: folder, standard: "hooks/hooks.json") {
            contents.hooks += FlowPluginContents.hooks(from: hooks)
        }
        for config in componentFiles("mcpServers", manifest: manifest, folder: folder, standard: ".mcp.json") {
            contents.servers += FlowPluginContents.servers(from: config, kind: .mcp)
        }
        for config in componentFiles("lspServers", manifest: manifest, folder: folder, standard: ".lsp.json") {
            contents.servers += FlowPluginContents.servers(from: config, kind: .lsp)
        }
        contents.binFiles = files(in: folder.appending(path: "bin", directoryHint: .isDirectory))
        return contents
    }

    /// The JSON of one component: the standard file, and what `plugin.json` adds inline or by path.
    private static func componentFiles(_ key: String, manifest: Data, folder: URL, standard: String) -> [Data] {
        var found: [Data] = []
        if let file = data(folder, standard) { found.append(file) }
        switch FlowPluginContents.reference(key, inManifest: manifest) {
        case .none:
            break
        case .inline(let inline):
            found.append(inline)
        case .files(let paths):
            for path in paths {
                let relative = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
                // A path out of the plugin is not the plugin's; claude would not load it either.
                guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains(".."), relative != standard,
                    let file = data(folder, relative)
                else { continue }
                found.append(file)
            }
        }
        return found
    }

    /// The Allow key of the plugin in `folder`: SHA-256 of every file but Markdown and `.git`, by path.
    package static func allowKey(of folder: URL) -> String {
        var hasher = SHA256()
        for path in files(in: folder) where !path.lowercased().hasSuffix(".md") {
            let file = folder.appending(path: path, directoryHint: .notDirectory)
            let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path(percentEncoded: false)))
            let bytes =
                target.map { Data("→\($0)".utf8) }
                ?? FileManager.default.contents(atPath: file.path(percentEncoded: false)) ?? Data()
            hasher.update(data: Data("\(path.utf8.count):\(path)\n\(bytes.count):".utf8))
            hasher.update(data: bytes)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Every file under `folder` but `.git`, by relative path, sorted; symlinks are not followed.
    private static func files(in folder: URL) -> [String] {
        let base = folder.path(percentEncoded: false)
        guard let enumerator = FileManager.default.enumerator(atPath: base) else { return [] }
        var found: [String] = []
        while let path = enumerator.nextObject() as? String {
            if path == ".git" || path.hasPrefix(".git/") {
                enumerator.skipDescendants()
                continue
            }
            let type = enumerator.fileAttributes?[.type] as? FileAttributeType
            if type == .typeRegular || type == .typeSymbolicLink { found.append(path) }
        }
        return found.sorted()
    }

    private static func markdownFiles(in folder: URL) -> [String] {
        files(in: folder).filter { $0.lowercased().hasSuffix(".md") }
    }

    private static func entries(_ folder: URL, _ path: String) -> [String] {
        let folder = folder.appending(path: path, directoryHint: .isDirectory).path(percentEncoded: false)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }
            .sorted()
    }

    private static func data(_ folder: URL, _ path: String) -> Data? {
        FileManager.default.contents(atPath: folder.appending(path: path).path(percentEncoded: false))
    }

    /// Puts `staging` in place of `target`; the old folder is deleted.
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

    /// The home folder without a trailing slash, for `~` in a source's text.
    package static var home: String {
        var path = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        if path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func reason(_ error: any Error) -> String {
        switch error {
        case GitError.commandFailed(_, _, let message) where !message.isEmpty: message
        case GitError.timedOut: "it took too long"
        case GitError.gitNotFound: "git is not installed"
        case PersistenceError.writeFailed(_, let reason), PersistenceError.readFailed(_, let reason): reason
        default: error.localizedDescription
        }
    }

    // MARK: - ~/.claude

    package func claudeHomeItems() -> [ClaudeHomeItem] {
        var items: [ClaudeHomeItem] = []
        for file in Self.entries(claudeHome, "agents") where file.hasSuffix(".md") {
            guard let text = readText(claudeHome.appending(path: "agents/\(file)")) else { continue }
            items.append(.agent(file: file, text: text))
        }
        for folder in Self.entries(claudeHome, "skills") {
            let skill = claudeHome.appending(path: "skills/\(folder)", directoryHint: .isDirectory)
            guard let text = readText(skill.appending(path: "SKILL.md")) else { continue }
            items.append(.skill(folder: folder, text: text, otherFiles: max(0, Self.files(in: skill).count - 1)))
        }
        for file in Self.entries(claudeHome, "commands") where file.hasSuffix(".md") {
            guard let text = readText(claudeHome.appending(path: "commands/\(file)")) else { continue }
            items.append(.command(file: file, text: text))
        }
        return items
    }

    private func readText(_ file: URL) -> String? {
        let path = file.path(percentEncoded: false)
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        guard size <= Self.readLimit, let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Export

    package func export(_ flow: Flow, imported: [ImportedFlowPlugin], to folder: URL) throws(FlowPluginError) {
        let path = folder.path(percentEncoded: false)
        guard !FileManager.default.fileExists(atPath: path) else { throw .exportExists(path) }
        let staging = folder.deletingLastPathComponent().appending(
            path: ".\(folder.lastPathComponent).\(UUID().uuidString).tmp",
            directoryHint: .isDirectory
        )
        do {
            for (relative, text) in FlowPluginExport.files(of: flow, imported: imported) {
                let file = staging.appending(path: relative, directoryHint: .notDirectory)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Data(text.utf8).write(to: file)
            }
            // rename(2) would replace an empty folder made meanwhile; the check above already asked.
            guard rename(staging.path(percentEncoded: false), path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw .writeFailed(error.localizedDescription)
        }
    }
}
