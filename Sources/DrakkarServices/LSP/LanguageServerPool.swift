import DrakkarCore
import DrakkarModel
import Foundation
import os

/// Language servers of one repository, for the editor and go-to-definition.
package protocol LanguageServerProvider: Sendable {
    /// State changes and diagnostics of every server in the pool.
    var events: AsyncStream<LanguageServerEvent> { get }
    /// The registry language of a file, `nil` when no server is configured for it.
    func language(forFile path: String, firstLine: String) async -> String?
    /// Whether a server for the file is configured and installed, without starting it.
    func availability(forFile path: String, firstLine: String) async -> LanguageServerAvailability
    /// The server for a file, started if needed.
    ///
    /// - Throws: `LSPError.noServer` or `.notInstalled` when there is nothing to start,
    ///   `LSPError` when the server fails to start.
    func session(forFile path: String, firstLine: String) async throws -> any LanguageServerSession
    /// The running server for a file, never starting one: the editor uses it to decide whether a
    /// typed character is a trigger without waiting for a start.
    func runningSession(forFile path: String, firstLine: String) async -> (any LanguageServerSession)?
    /// Counts a request to the running server of `key` as use, so the pool stops the server used
    /// least recently rather than the one started first.
    func markUsed(_ key: LanguageServerKey) async
    /// Stops every server.
    func stopAll() async
}

/// Servers keyed by (language, project root), the way Neovim keys them by `name` and `root_dir`:
/// files of one project share a server, and a monorepo with two `composer.json` gets one per
/// subproject unless the registry says `rootsMode: git`.
package actor LanguageServerPool: LanguageServerProvider {
    /// Running servers kept at once; starting another stops the least recently used.
    package static let maximumServers = 4

    package nonisolated let events: AsyncStream<LanguageServerEvent>
    private let sink: AsyncStream<LanguageServerEvent>.Continuation
    private let repositoryRoot: String
    private let locator: LanguageServerLocator
    /// The folders of the repository that hold worktrees, which servers with an exclude setting skip.
    private let worktreeFolders: [String]
    private var live: [LanguageServerKey: LanguageServer] = [:]
    /// Keys of `live`, least recently used first.
    private var usage: [LanguageServerKey] = []
    /// Starts in flight: a second request for the same key waits for the first instead of
    /// starting a twin server that would write into the same index.
    private var starting: [LanguageServerKey: Task<LanguageServer, any Error>] = [:]
    private var configCache: [String: (modified: Date, file: LanguageServerConfigFile?)] = [:]
    /// Grows with every `stopAll`: a start that began before it must not add its server afterwards.
    private var generation = 0
    /// Servers started so far: the serial of the last one.
    private var serials = 0
    private static let log = Logger(subsystem: "dev.drakkar", category: "lsp")

    /// Makes an empty pool for a repository.
    ///
    /// - Parameters:
    ///   - repositoryRoot: The git root; project roots are searched below it.
    ///   - locator: File-system lookups, `LanguageServerLocator.standard()` in the app.
    ///   - agents: The agents whose copy folders servers skip.
    package init(
        repositoryRoot: String,
        locator: LanguageServerLocator,
        agents: AgentRegistry = AgentAdapters.registry
    ) {
        self.repositoryRoot = (repositoryRoot as NSString).standardizingPath
        self.locator = locator
        worktreeFolders = WorktreeExcludes.folders(agents: agents)
        (events, sink) = AsyncStream.makeStream(of: LanguageServerEvent.self)
    }

    package func language(forFile path: String, firstLine: String) -> String? {
        registry().language(forPath: path, firstLine: firstLine)
    }

    package func availability(forFile path: String, firstLine: String) -> LanguageServerAvailability {
        guard let resolved = try? resolve(path, firstLine: firstLine) else { return .unsupported }
        guard let executable = locator.executable(named: resolved.spec.command[0]) else {
            return .notInstalled(language: resolved.spec.language, message: resolved.spec.notInstalledMessage)
        }
        return .available(language: resolved.spec.language, executable: executable)
    }

    package func session(forFile path: String, firstLine: String) async throws -> any LanguageServerSession {
        let (key, spec) = try resolve(path, firstLine: firstLine)
        if let server = live[key] {
            if await server.isAlive() {
                markUsed(key)
                return server
            }
            // Re-check after await: another caller may already have replaced the dead server.
            if live[key] === server {
                live[key] = nil
                usage.removeAll { $0 == key }
                await server.stop()
            }
        }
        if let pending = starting[key] {
            return try await pending.value
        }
        if let server = live[key] {
            return server
        }
        guard let executable = locator.executable(named: spec.command[0]) else {
            sink.yield(.state(key, .notInstalled(message: spec.notInstalledMessage)))
            throw LSPError.notInstalled(spec.notInstalledMessage)
        }
        let environment = locator.serverEnvironment(extra: spec.env)
        serials += 1
        let server = LanguageServer(spec: spec, root: key.root, serial: serials) { [sink] event in sink.yield(event) }
        let start = Task {
            try await server.start(executable: executable, environment: environment)
            return server
        }
        starting[key] = start
        defer { starting[key] = nil }
        let startedIn = generation
        let started = try await start.value
        // Re-check after await: stopAll() may have run during the start, and the server it
        // could not see must not survive it.
        guard generation == startedIn, !Task.isCancelled else {
            await started.stop()
            throw CancellationError()
        }
        live[key] = started
        markUsed(key)
        await evictLeastRecentlyUsed()
        return started
    }

    package func runningSession(forFile path: String, firstLine: String) async -> (any LanguageServerSession)? {
        guard let (key, _) = try? resolve(path, firstLine: firstLine), let server = live[key] else { return nil }
        return await server.isAlive() ? server : nil
    }

    package func stopAll() async {
        generation += 1
        let servers = Array(live.values)
        live.removeAll()
        usage.removeAll()
        for pending in starting.values { pending.cancel() }
        for server in servers {
            await server.stop()
        }
    }

    // MARK: - Resolution

    private func resolve(_ path: String, firstLine: String) throws -> (key: LanguageServerKey, spec: LanguageServerSpec)
    {
        let registry = registry()
        let file = path.hasPrefix("/") ? path : repositoryRoot + "/" + path
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        let noServer = LSPError.noServer("no language server configured for \(ext.isEmpty ? name : "." + ext)")
        guard let language = registry.language(forPath: file, firstLine: firstLine),
            let probe = registry.spec(
                for: language,
                placeholders: locator.placeholders(language: language, root: repositoryRoot),
                worktreeFolders: worktreeFolders
            )
        else { throw noServer }
        let root = locator.projectRoot(for: file, spec: probe, repositoryRoot: repositoryRoot)
        // The spec is rebuilt for the found root: `${CACHE}` and `${ROOT}` are expanded in it, and
        // with the repository root two subprojects would share one index between two processes.
        guard root != repositoryRoot else { return (LanguageServerKey(language: language, root: root), probe) }
        guard
            let spec = registry.spec(
                for: language,
                placeholders: locator.placeholders(language: language, root: root),
                worktreeFolders: worktreeFolders
            )
        else {
            throw noServer
        }
        return (LanguageServerKey(language: language, root: root), spec)
    }

    private func registry() -> LanguageServerRegistry {
        let user = configFile(at: locator.userConfigPath, inRepository: false)
        let repository = configFile(
            at: repositoryRoot + "/" + LanguageServerLocator.projectConfigPath,
            inRepository: true
        )
        return LanguageServerRegistry(levels: [BuiltInLanguageServers.file] + [user, repository].compactMap(\.self))
    }

    /// Reads a config level, re-reading only when the file changed; a broken file is skipped and logged.
    ///
    /// A file inside the repository loses the fields that decide what runs; see
    /// `LanguageServerConfigFile.restrictedToRepository()`.
    private func configFile(at path: String, inRepository: Bool) -> LanguageServerConfigFile? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
            let modified = attributes[.modificationDate] as? Date
        else {
            configCache[path] = nil
            return nil
        }
        if let cached = configCache[path], cached.modified == modified { return cached.file }
        var file: LanguageServerConfigFile?
        do {
            file = try LanguageServerConfigFile(data: Data(contentsOf: URL(filePath: path)))
            if inRepository, let parsed = file {
                let restricted = parsed.restrictedToRepository()
                file = restricted.file
                if !restricted.ignored.isEmpty {
                    let fields = restricted.ignored.joined(separator: ", ")
                    Self.log.notice(
                        "ignored \(fields, privacy: .public) in \(path, privacy: .private): only the user's lsp.json may set them"
                    )
                }
            }
        } catch {
            Self.log.error("ignoring \(path, privacy: .private): \(String(describing: error), privacy: .public)")
        }
        configCache[path] = (modified, file)
        return file
    }

    // MARK: - Usage

    package func markUsed(_ key: LanguageServerKey) {
        guard live[key] != nil else { return }
        usage.removeAll { $0 == key }
        usage.append(key)
    }

    private func evictLeastRecentlyUsed() async {
        while usage.count > Self.maximumServers {
            let oldest = usage.removeFirst()
            if let server = live.removeValue(forKey: oldest) {
                await server.stop()
            }
        }
    }
}
