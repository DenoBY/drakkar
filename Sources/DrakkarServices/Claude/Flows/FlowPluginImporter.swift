import CryptoKit
import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Imported plugins under `<AppSupport>/flow-plugins/claude/imported/<slug>@<version>/`, their sources
/// and copies in `flow-plugins/claude/imported.json`, Allows in `<AppSupport>/flow-plugin-approvals.json`.
///
/// Every copy is a new folder, never written over: `<version>` is the start of the SHA-256 of all its
/// files (paths, bytes and exec bits, Markdown too, `.git` dropped). A plugin keeps two copies at most: the
/// newest (`current`) and the one projects load (`loaded`, the newest the user allowed or that runs
/// nothing), so an Update waiting for Allow never reaches a running project. The Allow key is that
/// same hash: any changed file, a script a hook runs or a skill's `` !`command` `` included, asks
/// again. A link that stays in the plugin stays a link; one out of it is copied in from a folder and
/// refused from git, within ``Limits``. A copy loads only as it is on disk now: one changed in place
/// since its Allow, or given a link out, waits until the Allow of a new copy (``stageCopy(of:)``)
/// or an Update; reading never writes.
/// Nothing in `~/.claude` is written.
package actor FlowPluginImporter: FlowPluginImports {
    private static let log = DrakkarLog(.flows)

    /// The folder of imported plugins inside `flow-plugins/claude/`.
    package static let folderName = "imported"
    /// The approvals file of imported plugins in the Application Support folder.
    package static let approvalsName = "flow-plugin-approvals.json"
    private static let stagePrefix = ".stage-"
    /// A file of `~/.claude` larger than this is skipped.
    private static let readLimit = 1 << 20

    private let root: URL
    private let sourcesURL: URL
    private let support: AppSupportFolder
    private let git: any GitClient
    private let claudeHome: URL
    private let limits: Limits
    private var approvals: FlowApprovals?
    private var records: [String: Record]?
    private var cleaned = false
    /// `imported.json` could not be read this launch, or is a newer Drakkar's: no copy counts as unused, since no
    /// record says
    /// which ones are kept.
    private var keepsCopies = false

    /// Creates the importer; nothing is read or written until asked.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - git: Clones plugins from git.
    ///   - claudeHome: Claude Code's folder, `~/.claude`, read only.
    ///   - limits: How much a copy may hold; smaller in tests.
    package init(folder: AppSupportFolder, git: any GitClient, claudeHome: URL, limits: Limits = Limits()) {
        let plugins = ClaudeFlowPlugins.root(in: folder)
        root = plugins.appending(path: Self.folderName, directoryHint: .isDirectory)
        sourcesURL = plugins.appending(path: "imported.json", directoryHint: .notDirectory)
        support = folder
        self.git = git
        self.claudeHome = claudeHome
        self.limits = limits
    }

    /// How much a copy of a plugin may hold.
    package struct Limits: Sendable {
        /// Files and folders the links out of a plugin from a folder may bring in.
        ///
        /// A skill folder's limit, larger. The plugin's own files are the user's folder and are not
        /// counted, so an installed `node_modules` does not stop it.
        package var linkFiles = 5000
        package var linkBytes = 200 << 20
        /// Entries of a plugin from git, all of it, counted before its files are written.
        package var gitFiles = 50_000
        package var gitBytes = 1 << 30

        package init() {}
    }

    /// `imported.json`: `{"version": 2, …}`.
    private var sourcesFile: VersionedFile<StoredRecords> {
        VersionedFile(url: sourcesURL, version: 2)
    }

    /// Where an unreadable `imported.json` is moved.
    private var brokenSourcesFile: URL {
        sourcesURL.deletingLastPathComponent().appending(path: "imported.broken.json")
    }

    /// The copy `name` (`<slug>@<version>`) in the imported folder.
    private func folder(_ name: String) -> URL {
        root.appending(path: name, directoryHint: .isDirectory)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    // MARK: - Imported

    package func imported() -> ImportedFlowPlugins {
        removeUnusedCopies()
        let records = loadedRecords()
        var found = ImportedFlowPlugins()
        for slug in records.keys.sorted() {
            guard let record = records[slug] else { continue }
            let current = folder(record.currentName(slug))
            let problem: UnreadableFlowPlugin.Problem
            if exists(current) {
                do {
                    found.readable.append(try plugin(slug, record: record))
                    continue
                } catch {
                    problem = .manifest(error)
                }
            } else {
                problem = .copyMissing(FlowPluginSource.shown(current.path(percentEncoded: false), home: Self.home))
            }
            Self.log.error(
                "Imported plugin unreadable",
                detail: "\(slug): \(String(describing: problem))"
            )
            found.unreadable.append(UnreadableFlowPlugin(slug: slug, source: record.source, problem: problem))
        }
        return found
    }

    private func plugin(_ slug: String, record: Record) throws(FlowPluginError) -> ImportedFlowPlugin {
        let current = folder(record.currentName(slug))
        guard exists(current) else { throw .notImported(slug) }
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
                // The copy as it is on disk now: one changed in place since its Allow waits again. The store
                // reads again before it links and before an agent starts; a session running already keeps
                // what it loaded.
                guard exists(copy) else { return nil }
                if copy == current { return allowed ? copy : nil }
                guard let read = try? Self.contents(of: copy) else { return nil }
                return mayLoad(copy, key: read.needsAllow ? Self.allowKey(of: copy) : nil) ? copy : nil
            },
            currentFolder: current
        )
    }

    /// Whether the copy `folder` may load as it is.
    ///
    /// It runs nothing or the user allowed its files, and no link leads out of it, whose target
    /// could change what claude reads without changing the key. Allow or Update copies such a
    /// link's target in.
    private func mayLoad(_ folder: URL, key: String?) -> Bool {
        guard Self.outsideLinks(in: folder).isEmpty else { return false }
        return key.map { loadedApprovals().keys.contains($0) } ?? true
    }

    // MARK: - Staging

    package func stage(folder source: URL) throws(FlowPluginError) -> FlowPluginStage {
        let manifest = source.appending(path: ".claude-plugin/plugin.json", directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: manifest.path(percentEncoded: false)) else { throw .noManifest }
        let staging = try newStage()
        do {
            // A link out of the user's folder is followed where it is: the copy holds what it points
            // to, and the Allow key covers it.
            try Self.copyPlugin(source, to: staging, mayLeave: true, limits: limits)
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
            // Its size is read from the tree before a file is written, so a huge tree is never checked out.
            // Changes run to their end before the staging folder is removed: a host's clone goes on when the
            // import is cancelled.
            let git = git
            try await toItsEnd { try await git.cloneWithoutCheckout(url, into: staging) }
            let limit = GitTreeSize(files: limits.gitFiles, bytes: limits.gitBytes)
            let size = try await git.treeSize(in: staging, stoppingPast: limit)
            guard !size.exceeds(limit) else {
                throw FlowPluginError.tooBig(files: limits.gitFiles, megabytes: limits.gitBytes >> 20)
            }
            try await toItsEnd { try await git.checkoutHead(in: staging) }
        } catch let error as FlowPluginError {
            try? FileManager.default.removeItem(at: staging)
            throw error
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

    package func stageCopy(of slug: String) throws(FlowPluginError) -> FlowPluginStage {
        guard let record = loadedRecords()[slug] else { throw .notImported(slug) }
        let current = folder(record.currentName(slug))
        guard exists(current) else { throw .notImported(slug) }
        let staging = try newStage()
        do {
            let mayLeave = if case .folder = record.source { true } else { false }
            try Self.copyPlugin(current, to: staging, mayLeave: mayLeave, limits: limits)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        return try finish(staging, source: record.source, slug: slug)
    }

    private func newStage() throws(FlowPluginError) -> URL {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            throw .writeFailed(error.localizedDescription)
        }
        return root.appending(path: Self.stagePrefix + UUID().uuidString, directoryHint: .isDirectory)
    }

    /// Reads a staged copy: drops `.git`, refuses a link out of it (a clone's; a folder's were copied
    /// in), checks the name, works out its folder and Allow key.
    private func finish(_ staging: URL, source: FlowPluginSource, slug fixed: String?) throws(FlowPluginError)
        -> FlowPluginStage
    {
        try? FileManager.default.removeItem(at: staging.appending(path: ".git", directoryHint: .isDirectory))
        do {
            if let link = Self.outsideLinks(in: staging).first { throw FlowPluginError.linksOut(link) }
            let contents = try Self.contents(of: staging)
            let slug =
                fixed
                ?? FlowSlug.make(from: contents.name, fallback: "plugin", reserved: ClaudeFlowDialect.reservedNames)
            if slug == ClaudeFlowPlugin.pluginName || contents.name.lowercased() == ClaudeFlowPlugin.pluginName {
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
            if !exists(folder(name)) {
                try FileManager.default.moveItem(at: staging, to: folder(name))
            } else if Self.allowKey(of: folder(name)) == hash {
                // The same files are kept already; the copy projects load is never written over.
                try FileManager.default.removeItem(at: staging)
            } else {
                // Edited in place since its import: the name no longer says what it holds, so the
                // staged files, which it was named after, take its place.
                try replace(folder(name), with: staging)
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

    /// Moves `staging` to `copy`, setting the old copy aside first so a failed move puts it back.
    private func replace(_ copy: URL, with staging: URL) throws {
        let aside = root.appending(path: Self.stagePrefix + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: copy, to: aside)
        do {
            try FileManager.default.moveItem(at: staging, to: copy)
        } catch {
            try? FileManager.default.moveItem(at: aside, to: copy)
            throw error
        }
        try? FileManager.default.removeItem(at: aside)
    }

    package func discard(_ stage: FlowPluginStage) {
        guard stage.id.hasPrefix(Self.stagePrefix) else { return }
        try? FileManager.default.removeItem(at: root.appending(path: stage.id, directoryHint: .isDirectory))
    }

    package func allow(_ slug: String, as shownKey: String) throws(FlowPluginError) {
        guard var record = loadedRecords()[slug] else { throw .notImported(slug) }
        let current = try plugin(slug, record: record)
        guard current.allowKey == shownKey else { throw .changedSince }
        // A copy with a link out never loads; its Allow goes through ``stageCopy(of:)`` and commit.
        guard Self.outsideLinks(in: folder(record.currentName(slug))).isEmpty else { throw .changedSince }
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
            Self.log.error(
                "Forgetting an imported plugin failed",
                detail: String(describing: error.message(dialect: ClaudeFlowDialect()))
            )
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
        switch sourcesFile.read() {
        case .missing:
            break
        case .content(let stored, _):
            read = stored.plugins
        case .newer(let version), .older(let version):
            // Never written over: an import fails until a Drakkar that reads it is back.
            keepsCopies = true
            Self.log.error("The list of imported plugins is of version \(version), not 2; left as it is")
        case .unreadable(let reason):
            keepsCopies = true
            Self.log.error("Unreadable list of imported plugins, moved aside", detail: reason)
            _ = sourcesFile.setAside()
        case .broken(let error):
            // Moved aside, so the next import does not replace it with its one record.
            keepsCopies = true
            let broken = sourcesFile.setAside()
            Self.log.error(
                "Unreadable list of imported plugins, moved aside",
                error: error,
                context: broken?.path(percentEncoded: false) ?? "nowhere"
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
        do throws(VersionedFileError) {
            try sourcesFile.write(StoredRecords(plugins: updated))
        } catch {
            throw .writeFailed(error.sentence)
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
    private struct Record: Codable, Sendable, Equatable {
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

    private struct StoredRecords: Codable, Sendable {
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
        var unchecked: [String] = []
        let hooks = componentJSON("hooks", manifest: manifest, folder: folder, standard: Self.hooksFile, &unchecked)
        for json in hooks {
            let read = FlowPluginContents.hooks(from: json.data)
            contents.hooks += read.hooks
            unchecked += read.unread.map(json.note)
        }
        for (key, standard, kind) in [
            ("mcpServers", ".mcp.json", FlowPluginServer.Kind.mcp), ("lspServers", ".lsp.json", .lsp),
        ] {
            for json in componentJSON(key, manifest: manifest, folder: folder, standard: standard, &unchecked) {
                let read = FlowPluginContents.servers(from: json.data, kind: kind)
                contents.servers += read.servers
                unchecked += read.unread.map(json.note)
            }
        }
        contents.programs = files(in: folder.appending(path: "bin", directoryHint: .isDirectory)).map { "bin/" + $0 }
        contents.runningFiles = runningFiles(in: folder, manifest: manifest) + unchecked
        return contents
    }

    /// What `runningFiles` says after a part Drakkar does not check.
    private static let uncheckedNote = "which Drakkar does not check"

    /// The keys of `plugin.json` that only describe the plugin.
    private static let quietManifestKeys: Set<String> = [
        "$schema", "name", "displayName", "version", "description", "author", "homepage", "repository", "license",
        "keywords",
    ]

    /// The keys of `plugin.json` ``contents(of:)`` reads; any other may run something, a new one included.
    private static let checkedManifestKeys: Set<String> = [
        "skills", "commands", "agents", "hooks", "mcpServers", "lspServers",
    ]

    /// The folders at a plugin's top whose files ``contents(of:)`` lists or checks, lowercased.
    ///
    /// Lowercased because the disk ignores case. Claude Code loads other folders too (`monitors/`, `workflows/`), and
    /// may add more.
    private static let checkedFolders: Set<String> = [
        ".claude-plugin", "skills", "commands", "agents", "hooks", "bin",
    ]

    /// The files at a plugin's top Claude Code does not run, besides Markdown, which is checked.
    private static let quietFiles: Set<String> = [
        ".mcp.json", ".lsp.json", "license", "license.txt", ".gitignore", ".gitattributes", ".ds_store",
    ]

    /// What runs in the plugin in `folder` besides its hooks, programs and servers: Markdown files
    /// that run commands, links out of it, and what Drakkar does not check: a `plugin.json` key or
    /// a folder or file at the top Drakkar does not read.
    private static func runningFiles(in folder: URL, manifest: Data) -> [String] {
        var running: [String] = []
        let keys = ((try? JSONSerialization.jsonObject(with: manifest)) as? [String: Any])?.keys.sorted() ?? []
        for key in keys where !quietManifestKeys.contains(key) && !checkedManifestKeys.contains(key) {
            running.append("plugin.json: \(key), \(uncheckedNote)")
        }
        for key in ["skills", "commands", "agents"]
        where FlowPluginContents.componentPaths(key, inManifest: manifest) == nil {
            running.append("plugin.json: \(key), written in a way Drakkar does not read")
        }
        let top = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for name in top.sorted() where name != ".git" {
            var isFolder: ObjCBool = false
            let path = folder.appending(path: name).path(percentEncoded: false)
            FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
            let lowercased = name.lowercased()
            if isFolder.boolValue {
                if !checkedFolders.contains(lowercased) { running.append("\(name)/, \(uncheckedNote)") }
            } else if !quietFiles.contains(lowercased), !lowercased.hasSuffix(".md") {
                running.append("\(name), \(uncheckedNote)")
            }
        }
        // Claude Code loads these from the standard folders, from any path plugin.json adds and
        // through links (`commands -> .`), and the disk ignores case (`Commands/`): every Markdown
        // file of the plugin is checked, a README too.
        for path in files(in: folder) where path.lowercased().hasSuffix(".md") {
            guard let data = data(folder, path), let text = String(data: data, encoding: .utf8),
                let runs = ClaudeSkillMarkdown.runs(markdown: text)
            else { continue }
            running.append("\(path): \(runs)")
        }
        for link in outsideLinks(in: folder) {
            running.append("\(link): \(FlowPluginContents.linkOutNote)")
        }
        return running
    }

    /// The JSON of one component and where it is, for what ``runningFiles`` says of a key in it
    /// Drakkar does not read.
    private struct ComponentJSON {
        var data: Data
        /// `hooks/hooks.json`, or `plugin.json: hooks` for JSON written into it.
        var place: String
        var isInline: Bool

        /// The note on `key` of it, `""` for all of it.
        func note(_ key: String) -> String {
            let part = key.isEmpty ? place : place + (isInline ? "." : ": ") + key
            return "\(part), \(FlowPluginImporter.uncheckedNote)"
        }
    }

    /// The JSON of one component: the standard file, and what `plugin.json` adds inline or by path.
    ///
    /// What `plugin.json` adds in a way Drakkar does not read, such as an `.mcpb` bundle or a URL,
    /// goes to `unchecked`.
    private static func componentJSON(
        _ key: String,
        manifest: Data,
        folder: URL,
        standard: String,
        _ unchecked: inout [String]
    ) -> [ComponentJSON] {
        var found: [ComponentJSON] = []
        if let file = data(folder, standard) {
            found.append(ComponentJSON(data: file, place: standard, isInline: false))
        }
        guard let references = FlowPluginContents.references(key, inManifest: manifest) else {
            unchecked.append("plugin.json: \(key), written in a way Drakkar does not read")
            return found
        }
        for reference in references {
            switch reference {
            case .inline(let inline):
                found.append(ComponentJSON(data: inline, place: "plugin.json: \(key)", isInline: true))
            case .file(let path):
                guard !path.contains("://"), path.lowercased().hasSuffix(".json") else {
                    unchecked.append("plugin.json: \(key) \(path), \(uncheckedNote)")
                    continue
                }
                // A path out of the plugin is not the plugin's; claude would not load it either.
                guard let relative = FlowPluginContents.standardPath(path),
                    relative.lowercased() != standard.lowercased(), let file = data(folder, relative)
                else { continue }
                found.append(ComponentJSON(data: file, place: relative, isInline: false))
            }
        }
        return found
    }

    /// The Allow key and version of the plugin in `folder`: SHA-256 of every file but `.git`, by path.
    ///
    /// Markdown counts too: a hook may run a `.md` file, and a skill may run `` !`commands` ``. So does
    /// whether a file is executable: `chmod +x` turns a script into a program.
    package static func allowKey(of folder: URL) -> String {
        var hasher = SHA256()
        for path in files(in: folder) {
            let file = folder.appending(path: path, directoryHint: .notDirectory).path(percentEncoded: false)
            let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: file))
            let bytes = target.map { Data("→\($0)".utf8) } ?? FileManager.default.contents(atPath: file) ?? Data()
            let permissions = (try? FileManager.default.attributesOfItem(atPath: file)[.posixPermissions]) as? Int ?? 0
            // Only an executable file adds a mark, so a copy without one keeps the key it was allowed by.
            let mark = target == nil && permissions & 0o111 != 0 ? "x" : ""
            hasher.update(data: Data("\(path.utf8.count):\(path)\n\(bytes.count)\(mark):".utf8))
            hasher.update(data: bytes)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Links and size

    /// How many links deep a copy follows links out of the plugin.
    private static let linkDepth = 8

    /// One copy of a plugin being made, with what its links out have brought in so far.
    private struct PluginCopy {
        /// The real path of the plugin copied; a link that stays in it stays a link.
        var base: String
        /// Whether a link may lead out: a plugin from the user's folder, not from git.
        var mayLeave: Bool
        var limits: Limits
        var files = 0
        var bytes = 0

        /// Counts one file or folder of `size` bytes a link out brought in.
        ///
        /// - Throws: `FlowPluginError.linksTooBig` past a limit.
        mutating func take(_ size: Int) throws(FlowPluginError) {
            files += 1
            bytes += size
            guard files <= limits.linkFiles, bytes <= limits.linkBytes else {
                throw .linksTooBig(files: limits.linkFiles, megabytes: limits.linkBytes >> 20)
            }
        }

        /// Copies the item at `path` of the plugin, `shown` inside it, to `destination`.
        mutating func copyTree(_ path: String, shown: String, to destination: URL) throws(FlowPluginError) {
            let manager = FileManager.default
            do {
                let attributes = try manager.attributesOfItem(atPath: path)
                switch attributes[.type] as? FileAttributeType {
                case .typeSymbolicLink:
                    if let target = FlowPluginImporter.insideTarget(path, base: base) {
                        try manager.createSymbolicLink(
                            atPath: destination.path(percentEncoded: false),
                            withDestinationPath: FlowPluginImporter.keptLink(path, at: shown, to: target)
                        )
                    } else {
                        guard mayLeave else { throw FlowPluginError.linksOut(shown) }
                        try copyFollowing(path, shown: shown, to: destination, depth: 1, chain: [])
                    }
                case .typeRegular:
                    try manager.copyItem(atPath: path, toPath: destination.path(percentEncoded: false))
                case .typeDirectory:
                    try manager.createDirectory(at: destination, withIntermediateDirectories: false)
                    for name in try manager.contentsOfDirectory(atPath: path).sorted()
                    where !(shown.isEmpty && name == ".git") {
                        let inner = shown.isEmpty ? name : shown + "/" + name
                        try copyTree(path + "/" + name, shown: inner, to: destination.appending(path: name))
                    }
                default:
                    break
                }
            } catch let error as FlowPluginError {
                throw error
            } catch {
                throw .writeFailed(error.localizedDescription)
            }
        }

        /// Copies what `path` leads to, following every link from where it is, up to
        /// ``FlowPluginImporter/linkDepth`` links deep; `chain` holds the folders being copied around
        /// it, so a link back into one is a loop.
        mutating func copyFollowing(
            _ path: String,
            shown: String,
            to destination: URL,
            depth: Int,
            chain: [String]
        ) throws(FlowPluginError) {
            guard depth <= FlowPluginImporter.linkDepth, let real = FlowPluginImporter.realPath(URL(filePath: path)),
                !chain.contains(where: { PathKey.isWithin($0, real) })
            else { throw .linksOut(shown) }
            let manager = FileManager.default
            do {
                let attributes = try manager.attributesOfItem(atPath: real)
                switch attributes[.type] as? FileAttributeType {
                case .typeRegular:
                    try take(attributes[.size] as? Int ?? 0)
                    try manager.copyItem(atPath: real, toPath: destination.path(percentEncoded: false))
                case .typeDirectory:
                    try take(0)
                    try manager.createDirectory(at: destination, withIntermediateDirectories: false)
                    for name in try manager.contentsOfDirectory(atPath: real).sorted() {
                        let child = real + "/" + name
                        let isLink = (try? manager.destinationOfSymbolicLink(atPath: child)) != nil
                        try copyFollowing(
                            child,
                            shown: shown + "/" + name,
                            to: destination.appending(path: name),
                            depth: depth + (isLink ? 1 : 0),
                            chain: chain + [real]
                        )
                    }
                default:
                    break
                }
            } catch let error as FlowPluginError {
                throw error
            } catch {
                throw .writeFailed(error.localizedDescription)
            }
        }
    }

    /// The links of `folder` that lead out of it, by relative path.
    ///
    /// Such a link is written absolute, leads to nothing or somewhere else, or climbs out of the
    /// folder in its own words, which breaks once the copy moves. A link that stays in is kept: what
    /// it leads to is in the copy, and in the key.
    private static func outsideLinks(in folder: URL) -> [String] {
        guard let base = realPath(folder) else { return links(in: folder) }
        return links(in: folder).filter { relative in
            let path = folder.appending(path: relative).path(percentEncoded: false)
            guard insideTarget(path, base: base) != nil,
                let written = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
            else { return true }
            return !climbsIn(written, at: relative)
        }
    }

    /// Where the link at `path` leads inside the folder whose real path is `base`, relative to it
    /// (`""` for the folder itself); `nil` for a link written absolute or leading anywhere else.
    private static func insideTarget(_ path: String, base: String) -> String? {
        guard let written = try? FileManager.default.destinationOfSymbolicLink(atPath: path),
            !written.hasPrefix("/"), let target = realPath(URL(filePath: path))
        else { return nil }
        return PathKey.relative(target, to: base)
    }

    /// Whether the link text `written` of a link at `link` (a path in the plugin) stays in the
    /// plugin by its own words: its `..` never climb above the plugin's top.
    private static func climbsIn(_ written: String, at link: String) -> Bool {
        var parts = link.split(separator: "/").dropLast().map(String.init)
        for part in written.split(separator: "/") where part != "." {
            if part == ".." {
                guard !parts.isEmpty else { return false }
                parts.removeLast()
            } else {
                parts.append(String(part))
            }
        }
        return true
    }

    /// The text for the copy of the link at `path`, at `link` in the plugin and leading to `target`
    /// in it: as written when it stays in by its own words, else written again from the link's
    /// folder (`../../<folder>/x` → `../x`), so it still leads there once the copy moves.
    private static func keptLink(_ path: String, at link: String, to target: String) throws -> String {
        let written = try FileManager.default.destinationOfSymbolicLink(atPath: path)
        guard !climbsIn(written, at: link) else { return written }
        let from = link.split(separator: "/").dropLast().map(String.init)
        let to = target.split(separator: "/").map(String.init)
        let common = zip(from, to).prefix { $0 == $1 }.count
        let parts = Array(repeating: "..", count: from.count - common) + to.dropFirst(common)
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    /// Copies the plugin at `source` into the new folder `destination`, as Claude Code does when it
    /// installs one: a link that stays in the plugin stays a link; one that leads out is replaced by
    /// what it leads to, followed from where it is.
    ///
    /// - Parameters:
    ///   - source: The plugin's folder.
    ///   - destination: Where the copy goes; it does not exist yet.
    ///   - mayLeave: Whether a link may lead out: a plugin from the user's folder, not from git.
    ///   - limits: What links out may bring in.
    /// - Throws: `FlowPluginError.linksOut`, `linksTooBig`, `writeFailed`.
    private static func copyPlugin(
        _ source: URL,
        to destination: URL,
        mayLeave: Bool,
        limits: Limits
    ) throws(FlowPluginError) {
        guard let base = realPath(source) else { throw .writeFailed(source.lastPathComponent) }
        var copy = PluginCopy(base: base, mayLeave: mayLeave, limits: limits)
        try copy.copyTree(base, shown: "", to: destination)
    }

    /// The path of `url` with every symlink resolved, `nil` when it leads to nothing.
    private static func realPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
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
        return ClaudeSkillMarkdown.item(markdown: String(data: data, encoding: .utf8) ?? "", fallback: fallback)
    }

    /// The hooks file of a plugin, inside its copy.
    package static let hooksFile = "hooks/hooks.json"

    /// The path inside the copy `folder` of the skill or command claude knows as `name`, as
    /// ``contents(of:)`` lists it; `nil` when none has that name.
    package static func skillFile(named name: String, in folder: URL) -> String? {
        for entry in entries(folder, "skills")
        where item(folder, "skills/\(entry)/SKILL.md", fallback: entry)?.name == name {
            return "skills/\(entry)/SKILL.md"
        }
        let command = "commands/\(name).md"
        return data(folder, command) == nil ? nil : command
    }

    /// The path inside the copy `folder` of the agent claude knows as `name`; `nil` for none.
    package static func agentFile(named name: String, in folder: URL) -> String? {
        entries(folder, "agents").filter { $0.hasSuffix(".md") }
            .first { item(folder, "agents/\($0)", fallback: String($0.dropLast(3)))?.name == name }
            .map { "agents/\($0)" }
    }

    /// The bytes of the file at `path` inside the copy `folder`; `nil` when there is none.
    package static func file(_ path: String, in folder: URL) -> Data? {
        data(folder, path)
    }

    @concurrent
    nonisolated package func contents(ofCopy folder: URL) async -> FlowPluginContents? {
        try? Self.contents(of: folder)
    }

    @concurrent
    nonisolated package func file(of part: FlowPluginPart, named name: String, in folder: URL) async
        -> FlowPluginFile?
    {
        let path: String? =
            switch part {
            case .skill: Self.skillFile(named: name, in: folder)
            case .agent: Self.agentFile(named: name, in: folder)
            case .hooks: Self.hooksFile
            }
        guard let path, let data = Self.file(path, in: folder) else { return nil }
        return FlowPluginFile(path: path, data: data)
    }

    /// The home folder without a trailing slash, for `~` in a source's text.
    package static var home: String {
        var path = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        if path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func reason(_ error: any Error) -> String {
        switch error {
        case GitError.commandFailed(_, _, let message, _) where !message.isEmpty: message
        case GitError.timedOut: "it took too long"
        case GitError.gitNotFound: "git is not installed"
        case PersistenceError.writeFailed(_, let reason), PersistenceError.readFailed(_, let reason): reason
        default: error.localizedDescription
        }
    }

    // MARK: - ~/.claude

    package func homeItems() -> [AgentHomeItem] {
        var items: [AgentHomeItem] = []
        for file in Self.entries(claudeHome, "agents") where file.hasSuffix(".md") {
            guard let text = readText(claudeHome.appending(path: "agents/\(file)")) else { continue }
            items.append(ClaudeHomeItems.agent(file: file, text: text))
        }
        for folder in Self.entries(claudeHome, "skills") {
            let skill = claudeHome.appending(path: "skills/\(folder)", directoryHint: .isDirectory)
            guard let text = readText(skill.appending(path: "SKILL.md")) else { continue }
            // Read only, like everything in ~/.claude: the files are copied when the user adds the skill.
            do throws(FlowFileError) {
                let contents = try FlowSkillFolder.read(skill)
                items.append(
                    ClaudeHomeItems.skill(folder: folder, text: text, files: contents.files, left: contents.skipped)
                )
            } catch {
                items.append(
                    ClaudeHomeItems.skill(folder: folder, text: text, left: ["the other files: \(error.message)"])
                )
            }
        }
        for file in Self.entries(claudeHome, "commands") where file.hasSuffix(".md") {
            guard let text = readText(claudeHome.appending(path: "commands/\(file)")) else { continue }
            items.append(ClaudeHomeItems.command(file: file, text: text))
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
        label: FlowExportLabel,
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
            try FlowPluginExport.write(files, into: staging)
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
