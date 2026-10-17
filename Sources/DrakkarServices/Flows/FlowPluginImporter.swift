import CryptoKit
import DrakkarCore
import Foundation
import os

/// The plugins imported into flows, the agents and skills of `~/.claude`, and Export.
package protocol FlowPluginImports: Sendable {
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

    /// Keeps a staged plugin as the plugin's newest copy, next to the copy projects load.
    ///
    /// - Parameters:
    ///   - stage: The staged plugin as it was shown.
    ///   - allowing: The user's Allow of what it runs, as shown.
    /// - Returns: The plugin; without Allow, a copy that runs something waits for it (projects keep
    ///   loading the copy allowed before), unless the user allowed exactly this before.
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
    ///   - flow: The flow, or the part of it a set exports as (``FlowPluginExport/part(ofSet:in:)``),
    ///     lines waiting for Allow already off; its slug names the plugin.
    ///   - imported: The imported plugins, named in its README.
    ///   - label: The plugin's description and origin.
    ///   - folder: A folder that does not exist yet.
    /// - Throws: `FlowPluginError.exportExists`, `writeFailed`.
    func export(_ flow: Flow, imported: [ImportedFlowPlugin], label: FlowPluginExport.Label, to folder: URL)
        async throws(FlowPluginError)
}

/// Imported plugins under `<AppSupport>/flow-plugins/imported/<slug>@<version>/`, their sources and
/// copies in `flow-plugins/imported.json`, Allows in `<AppSupport>/flow-plugin-approvals.json`.
///
/// Every copy is a new folder, never written over: `<version>` is the start of the SHA-256 of all its
/// files (paths and bytes, Markdown too, `.git` dropped). A plugin keeps two copies at most: the
/// newest (`current`) and the one projects load (`loaded`, the newest the user allowed or that runs
/// nothing), so an Update waiting for Allow never reaches a running project. The Allow key is that
/// same hash: any changed file, a script a hook runs or a skill's `` !`command` `` included, asks
/// again. A copy's symlinks are replaced by what they point to as it is made, and a copy loads only
/// as it is on disk now: one changed in place since its Allow, or given a symlink, waits again.
/// Nothing in `~/.claude` is written.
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
    private var records: [String: Record]?
    private var cleaned = false
    /// `imported.json` could not be read this launch: no copy counts as unused, since no record says
    /// which ones are kept.
    private var keepsCopies = false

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

    /// Where an unreadable `imported.json` is moved.
    private var brokenSourcesFile: URL {
        sourcesFile.deletingLastPathComponent().appending(path: "imported.broken.json")
    }

    /// The copy `name` (`<slug>@<version>`) in the imported folder.
    private func folder(_ name: String) -> URL {
        root.appending(path: name, directoryHint: .isDirectory)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    // MARK: - Imported

    package func imported() -> [ImportedFlowPlugin] {
        removeUnusedCopies()
        let records = loadedRecords()
        return records.keys.sorted().compactMap { slug in
            records[slug].flatMap { try? plugin(slug, record: $0) }
        }
    }

    private func plugin(_ slug: String, record: Record) throws(FlowPluginError) -> ImportedFlowPlugin {
        let current = folder(record.currentName(slug))
        guard exists(current) else { throw .notImported(slug) }
        // A copy made before links were followed, or given a link since: the link is replaced by
        // what it points to now, so the key covers it and Allow can take it.
        let mayLeave = if case .folder = record.source { true } else { false }
        try? Self.copyLinkTargets(in: current, mayLeave: mayLeave)
        let contents = try Self.contents(of: current)
        let key = contents.needsAllow ? Self.allowKey(of: current) : nil
        let allowed = mayLoad(current, key: key)
        // A record from before copies had versions has one folder, loaded only once allowed.
        let loaded = record.loaded ?? (record.current == nil && allowed ? slug : nil)
        return ImportedFlowPlugin(
            slug: slug,
            source: record.source,
            contents: contents,
            allowKey: key,
            isAllowed: allowed,
            loadedFolder: loaded.map(folder).flatMap { copy in
                // The copy as it is on disk now: one changed in place since its Allow waits again.
                // Scripts it runs may still change while a session has it loaded; the next read sees it.
                guard exists(copy) else { return nil }
                if copy == current { return allowed ? copy : nil }
                try? Self.copyLinkTargets(in: copy, mayLeave: mayLeave)
                guard let read = try? Self.contents(of: copy) else { return nil }
                return mayLoad(copy, key: read.needsAllow ? Self.allowKey(of: copy) : nil) ? copy : nil
            }
        )
    }

    /// Whether the copy `folder` may load as it is: it runs nothing or the user allowed its files,
    /// and it holds no symlink, whose target could change what claude reads without changing the key.
    private func mayLoad(_ folder: URL, key: String?) -> Bool {
        guard !Self.hasLinks(folder) else { return false }
        return key.map { loadedApprovals().keys.contains($0) } ?? true
    }

    // MARK: - Staging

    package func stage(folder source: URL) throws(FlowPluginError) -> FlowPluginStage {
        let manifest = source.appending(path: ".claude-plugin/plugin.json", directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: manifest.path(percentEncoded: false)) else { throw .noManifest }
        let staging = try newStage()
        do {
            // Links are followed where they are, in the user's folder, and may lead out of it: the
            // copy holds what they point to, and the Allow key covers it.
            try Self.copyFollowingLinks(
                source.path(percentEncoded: false),
                to: staging,
                within: nil,
                skipping: [".git"]
            )
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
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
        guard let source = loadedRecords()[slug]?.source else { throw .notImported(slug) }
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

    /// Reads a staged copy: drops `.git`, puts copies in place of its symlinks, checks the name,
    /// works out its folder and Allow key.
    private func finish(_ staging: URL, source: FlowPluginSource, slug fixed: String?) throws(FlowPluginError)
        -> FlowPluginStage
    {
        try? FileManager.default.removeItem(at: staging.appending(path: ".git", directoryHint: .isDirectory))
        do {
            try Self.copyLinkTargets(in: staging, mayLeave: false)
            let contents = try Self.contents(of: staging)
            let slug = fixed ?? FlowSlug.make(from: contents.name, fallback: "plugin")
            if slug == FlowPluginWriter.pluginName || contents.name.lowercased() == FlowPluginWriter.pluginName {
                throw FlowPluginError.reservedName(contents.name)
            }
            if fixed == nil, let existing = loadedRecords()[slug]?.source, existing != source {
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
        let hash = Self.allowKey(of: staging)
        let key = stage.contents.needsAllow ? hash : nil
        guard key == stage.allowKey else { throw .changedSince }
        let name = "\(stage.slug)@\(hash.prefix(Self.versionLength))"
        do {
            if exists(folder(name)) {
                // The same files are kept already; the copy projects load is never written over.
                try FileManager.default.removeItem(at: staging)
            } else {
                try FileManager.default.moveItem(at: staging, to: folder(name))
            }
        } catch {
            throw .writeFailed(error.localizedDescription)
        }
        if allowing, let key {
            try approve(key)
        }
        var record = loadedRecords()[stage.slug] ?? Record(source: stage.source)
        record.source = stage.source
        if record.current == nil, record.loaded == nil, let legacy = try? plugin(stage.slug, record: record) {
            record.loaded = legacy.loadedFolder?.lastPathComponent
        }
        record.current = name
        if key.map(loadedApprovals().keys.contains) ?? true {
            record.loaded = name
        }
        try save(stage.slug, record)
        removeUnusedCopies(of: stage.slug)
        return try plugin(stage.slug, record: record)
    }

    package func discard(_ stage: FlowPluginStage) {
        guard stage.id.hasPrefix(Self.stagePrefix) else { return }
        try? FileManager.default.removeItem(at: root.appending(path: stage.id, directoryHint: .isDirectory))
    }

    package func allow(_ slug: String, as shownKey: String) throws(FlowPluginError) {
        guard var record = loadedRecords()[slug] else { throw .notImported(slug) }
        let current = try plugin(slug, record: record)
        guard current.allowKey == shownKey else { throw .changedSince }
        try approve(shownKey)
        record.current = record.currentName(slug)
        record.loaded = record.current
        try save(slug, record)
        removeUnusedCopies(of: slug)
    }

    package func remove(_ slug: String) {
        var updated = loadedRecords()
        guard updated.removeValue(forKey: slug) != nil else { return }
        do {
            try write(updated)
        } catch {
            Self.log.error("Forgetting an imported plugin failed: \(error.message, privacy: .private)")
        }
        removeUnusedCopies(of: slug)
    }

    // MARK: - Files

    /// The length of `<version>` in a copy's folder name, in hex digits.
    private static let versionLength = 16

    private func loadedRecords() -> [String: Record] {
        if let records { return records }
        // Until the broken list is fixed or deleted, the copies it named are not unused: a later
        // launch reads a newer list without them.
        if exists(brokenSourcesFile) { keepsCopies = true }
        var read: [String: Record] = [:]
        do {
            if let data = try JSONFile.read(sourcesFile) {
                read = try JSONDecoder().decode(StoredRecords.self, from: data).plugins
            }
        } catch {
            // Moved aside, so the next import does not replace it with its one record.
            keepsCopies = true
            let broken = JSONFile.setAside(sourcesFile)
            Self.log.error(
                "Unreadable list of imported plugins, moved to \(broken?.path(percentEncoded: false) ?? "nowhere", privacy: .private): \(String(describing: error), privacy: .private)"
            )
        }
        records = read
        return read
    }

    private func save(_ slug: String, _ record: Record) throws(FlowPluginError) {
        var updated = loadedRecords()
        updated[slug] = record
        try write(updated)
    }

    private func write(_ updated: [String: Record]) throws(FlowPluginError) {
        do {
            try JSONFile.write(JSONFile.encode(StoredRecords(plugins: updated), for: sourcesFile), to: sourcesFile)
        } catch {
            throw .writeFailed(Self.reason(error))
        }
        records = updated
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

    /// Removes copies no record keeps, of `slug` or, once per launch, of every plugin, and staging
    /// folders a crash or a closed question left behind.
    private func removeUnusedCopies(of slug: String? = nil) {
        let records = loadedRecords()
        guard !keepsCopies else { return }
        if slug == nil {
            guard !cleaned else { return }
            cleaned = true
        }
        var kept: Set<String> = []
        for (name, record) in records {
            kept.insert(record.currentName(name))
            if let loaded = record.loaded { kept.insert(loaded) }
        }
        let items = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        for item in items where !kept.contains(item) {
            let owner = String(item.split(separator: "@", maxSplits: 1).first ?? "")
            let stale = slug.map { owner == $0 } ?? (item.hasPrefix(Self.stagePrefix) || !item.hasPrefix("."))
            guard stale else { continue }
            try? FileManager.default.removeItem(at: folder(item))
        }
    }

    /// What `imported.json` keeps of a plugin.
    private struct Record: Codable, Equatable {
        var source: FlowPluginSource
        /// The newest copy's folder, `<slug>@<version>`; `nil` in a record from before versions,
        /// whose one copy is the folder `<slug>`.
        var current: String?
        /// The copy projects load; `nil` when none was allowed.
        var loaded: String?

        init(source: FlowPluginSource, current: String? = nil, loaded: String? = nil) {
            self.source = source
            self.current = current
            self.loaded = loaded
        }

        private enum CodingKeys: String, CodingKey {
            case source, current, loaded
        }

        /// Also reads the record of a file from before versions: the source alone.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.contains(.source) else {
                self.init(source: try FlowPluginSource(from: decoder))
                return
            }
            self.init(
                source: try container.decode(FlowPluginSource.self, forKey: .source),
                current: try container.decodeIfPresent(String.self, forKey: .current),
                loaded: try container.decodeIfPresent(String.self, forKey: .loaded)
            )
        }

        func currentName(_ slug: String) -> String {
            current ?? slug
        }
    }

    private struct StoredRecords: Codable {
        /// Missing in a file written by hand.
        var version: Int? = 2
        var plugins: [String: Record]
    }

    // MARK: - Reading a plugin

    /// What the plugin in `folder` holds.
    ///
    /// - Throws: `FlowPluginError.noManifest`, `badManifest`.
    package static func contents(of folder: URL) throws(FlowPluginError) -> FlowPluginContents {
        guard let manifest = data(folder, ".claude-plugin/plugin.json") else { throw .noManifest }
        var contents = FlowPluginContents(name: try FlowPluginContents.name(fromManifest: manifest))
        contents.skills = entries(folder, "skills").compactMap { item(folder, "skills/\($0)/SKILL.md", fallback: $0) }
        for command in markdownFiles(in: folder.appending(path: "commands")) {
            let name = String(command.dropLast(3))
            // Claude Code names a command after its file, whatever its header says.
            guard let found = item(folder, "commands/\(command)", fallback: name) else { continue }
            contents.skills.append(FlowPluginItem(name: name, description: found.description))
        }
        contents.agents = entries(folder, "agents").filter { $0.hasSuffix(".md") }.compactMap {
            item(folder, "agents/\($0)", fallback: String($0.dropLast(3)))
        }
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
        for key in ["skills", "commands", "agents"]
        where FlowPluginContents.componentPaths(key, inManifest: manifest) == nil {
            contents.runningFiles.append("plugin.json: \(key), written in a way Drakkar does not read")
        }
        // Claude Code loads these from the standard folders and from any path plugin.json adds,
        // and the disk ignores case (`Commands/`): every Markdown file of the plugin is checked.
        for path in files(in: folder) where path.lowercased().hasSuffix(".md") {
            guard let data = data(folder, path), let text = String(data: data, encoding: .utf8),
                let runs = FlowPluginContents.runs(markdown: text)
            else { continue }
            contents.runningFiles.append("\(path): \(runs)")
        }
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
                // A path out of the plugin is not the plugin's; claude would not load it either.
                guard let relative = FlowPluginContents.standardPath(path),
                    relative.lowercased() != standard.lowercased(), let file = data(folder, relative)
                else { continue }
                found.append(file)
            }
        }
        return found
    }

    /// The Allow key and version of the plugin in `folder`: SHA-256 of every file but `.git`, by path.
    ///
    /// Markdown counts too: a hook may run a `.md` file, and a skill may run `` !`commands` ``.
    package static func allowKey(of folder: URL) -> String {
        var hasher = SHA256()
        for path in files(in: folder) {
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

    /// How deep folders reached through links may nest before a copy gives up on them.
    private static let linkDepth = 32

    /// Replaces each symlink in the copy `folder` with a copy of what it points to, as Claude Code
    /// itself does when it installs a plugin, so the Allow key covers what claude reads.
    ///
    /// Each link, and each link inside what it points to, is followed from where it is, so a link
    /// in a linked folder keeps pointing where it did.
    ///
    /// - Parameters:
    ///   - folder: The copy.
    ///   - mayLeave: Whether a link may point out of `folder`: a plugin from the user's folder, not
    ///     one from git.
    /// - Throws: `FlowPluginError.linksOut` for a link to nothing, around in a loop, or out of the
    ///   copy when it may not leave.
    private static func copyLinkTargets(in folder: URL, mayLeave: Bool) throws(FlowPluginError) {
        let found = links(in: folder)
        guard !found.isEmpty else { return }
        guard let base = realPath(folder) else { throw .writeFailed(folder.lastPathComponent) }
        for path in found {
            let link = folder.appending(path: path, directoryHint: .notDirectory)
            // A link inside what it points to is a loop; caught here, before its copy grows into itself.
            if let target = realPath(link), (base + "/" + path).hasPrefix(target + "/") { throw .linksOut(path) }
            let temporary = link.deletingLastPathComponent().appending(path: ".drakkar-link-\(UUID().uuidString)")
            do {
                try copyFollowingLinks(
                    link.path(percentEncoded: false),
                    to: temporary,
                    within: mayLeave ? nil : base,
                    shown: path
                )
                try FileManager.default.removeItem(at: link)
                try FileManager.default.moveItem(at: temporary, to: link)
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                throw error as? FlowPluginError ?? .writeFailed(error.localizedDescription)
            }
        }
        if let left = links(in: folder).first { throw .linksOut(left) }
    }

    /// Copies the file or folder at `path` to `destination`, following every link from where it is.
    ///
    /// - Parameters:
    ///   - path: Where the file, folder or link is.
    ///   - destination: Where its copy goes; it does not exist yet.
    ///   - within: A folder no link may lead out of; `nil` lets them go anywhere.
    ///   - shown: The path the error names, inside the plugin.
    ///   - skipping: Names left out at the top, such as `.git`.
    ///   - chain: The folders being copied around this one: a link back into one is a loop.
    /// - Throws: `FlowPluginError.linksOut`, `writeFailed`.
    private static func copyFollowingLinks(
        _ path: String,
        to destination: URL,
        within: String?,
        shown: String = "",
        skipping: Set<String> = [],
        chain: [String] = []
    ) throws(FlowPluginError) {
        guard chain.count < linkDepth, let real = realPath(URL(filePath: path)) else { throw .linksOut(shown) }
        if let within, real != within, !real.hasPrefix(within + "/") { throw .linksOut(shown) }
        guard !chain.contains(where: { $0 == real || $0.hasPrefix(real + "/") }) else { throw .linksOut(shown) }
        let manager = FileManager.default
        do {
            let type = try manager.attributesOfItem(atPath: real)[.type] as? FileAttributeType
            if type == .typeRegular {
                try manager.copyItem(atPath: real, toPath: destination.path(percentEncoded: false))
                return
            }
            guard type == .typeDirectory else { return }
            try manager.createDirectory(at: destination, withIntermediateDirectories: false)
            for name in try manager.contentsOfDirectory(atPath: real).sorted() where !skipping.contains(name) {
                try copyFollowingLinks(
                    real + "/" + name,
                    to: destination.appending(path: name),
                    within: within,
                    shown: shown.isEmpty ? name : shown + "/" + name,
                    chain: chain + [real]
                )
            }
        } catch let error as FlowPluginError {
            throw error
        } catch {
            throw .writeFailed(error.localizedDescription)
        }
    }

    /// The path of `url` with every symlink resolved, `nil` when it leads to nothing.
    private static func realPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Whether `folder` holds a symlink anywhere but in `.git`.
    private static func hasLinks(_ folder: URL) -> Bool {
        !links(in: folder).isEmpty
    }

    /// The symlinks under `folder` but `.git`, by relative path.
    private static func links(in folder: URL) -> [String] {
        files(in: folder).filter { path in
            let file = folder.appending(path: path, directoryHint: .notDirectory).path(percentEncoded: false)
            return (try? FileManager.default.destinationOfSymbolicLink(atPath: file)) != nil
        }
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

    /// The skill, command or agent in the file at `path`, `nil` when there is no file.
    private static func item(_ folder: URL, _ path: String, fallback: String) -> FlowPluginItem? {
        guard let data = data(folder, path) else { return nil }
        return FlowPluginItem(markdown: String(data: data, encoding: .utf8) ?? "", fallback: fallback)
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
            // Read only, like everything in ~/.claude: the files are copied when the user adds the skill.
            do throws(FlowFileError) {
                let contents = try FlowSkillFolder.read(skill)
                items.append(.skill(folder: folder, text: text, files: contents.files, left: contents.skipped))
            } catch {
                items.append(.skill(folder: folder, text: text, left: ["the other files: \(error.message)"]))
            }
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

    package func export(
        _ flow: Flow,
        imported: [ImportedFlowPlugin],
        label: FlowPluginExport.Label,
        to folder: URL
    ) throws(FlowPluginError) {
        let path = folder.path(percentEncoded: false)
        guard !FileManager.default.fileExists(atPath: path) else { throw .exportExists(path) }
        let staging = folder.deletingLastPathComponent().appending(
            path: ".\(folder.lastPathComponent).\(UUID().uuidString).tmp",
            directoryHint: .isDirectory
        )
        do {
            let files = FlowPluginExport.allFiles(of: flow, imported: imported, label: label)
            try FlowPluginWriter.write(files, into: staging)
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
