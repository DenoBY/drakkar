import DrakkarCore
import DrakkarModel
import Foundation

/// Language servers of one repository, for the editor and go-to-definition.
package protocol LanguageServerProvider: Sendable {
    /// State changes and diagnostics of every server in the pool.
    var events: AsyncStream<LanguageServerEvent> { get }
    /// The registry language of a file, `nil` when no server is configured for it.
    func language(forFile path: String, firstLine: String) async -> String?
    /// Whether a server for the file is configured and installed, without starting it.
    ///
    /// `copy` is the folder of the repository's copy the file is in, its checkout or a workspace: the project root
    /// is searched there, as in every method that takes it.
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability
    /// The server for a file, started if needed.
    ///
    /// - Throws: `LSPError.noServer` or `.notInstalled` when there is nothing to start,
    ///   `LSPError` when the server fails to start.
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession
    /// The running server for a file, never starting one: the editor uses it to decide whether a
    /// typed character is a trigger without waiting for a start.
    func runningSession(forFile path: String, in copy: String, firstLine: String) async
        -> (any LanguageServerSession)?
    /// Counts a request to the running server of `key` as use, so the pool stops the server used
    /// least recently rather than the one started first.
    func markUsed(_ key: LanguageServerKey) async
    /// Stops every server.
    func stopAll() async
    /// Stops the servers rooted in a copy that is gone, such as a deleted workspace.
    func stopServers(in copy: String) async
}

/// Servers keyed by (language, project root), the way Neovim keys them by `name` and `root_dir`:
/// files of one project share a server, and a monorepo with two `composer.json` gets one per
/// subproject unless the registry says `rootsMode: git`. A workspace is a copy of its own: its files are rooted in
/// it, so its server indexes and answers with the workspace's code rather than the checkout's.
///
/// The servers run on the project's machine, this Mac's host or a server's, the same way (`lsp.*`): it finds their
/// programs and project roots on its disk, and the repository's `lsp.json` is read there too; the user's `lsp.json`
/// is this Mac's.
package actor LanguageServerPool: LanguageServerProvider {
    /// Running servers kept at once; starting another stops the least recently used.
    package static let maximumServers = 4

    package nonisolated let events: AsyncStream<LanguageServerEvent>
    private let sink: AsyncStream<LanguageServerEvent>.Continuation
    private let repositoryRoot: String
    private let locator: LanguageServerLocator
    private let machine: any LanguageServerMachine
    private let files: any ProjectFiles
    /// The name of a server the project is on, for the words of a missing program; `nil` on this Mac.
    private let machineName: String?
    /// Where the machine keeps what servers need, asked once.
    private var surroundings: LanguageServerSearch?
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
    /// Starts in flight whose copy went meanwhile: they must not add their server afterwards either.
    private var abandoned: Set<LanguageServerKey> = []
    /// Servers started so far: the serial of the last one.
    private var serials = 0
    private static let log = DrakkarLog(.editor)

    /// Makes an empty pool for a repository.
    ///
    /// - Parameters:
    ///   - repositoryRoot: The git root on its machine, the checkout: its `lsp.json` configures the servers of every
    ///     copy.
    ///   - locator: The user's `lsp.json` and environment, `LanguageServerLocator.standard()` in the app.
    ///   - machine: The machine the repository is on, which runs its servers.
    ///   - files: The files of that machine, where the repository's `lsp.json` is read; the pool serves the
    ///     repository with them.
    ///   - machineName: The name of a server the repository is on; `nil` for this Mac.
    ///   - agents: The agents whose copy folders servers skip.
    package init(
        repositoryRoot: String,
        locator: LanguageServerLocator,
        machine: any LanguageServerMachine,
        files: any ProjectFiles,
        machineName: String? = nil,
        agents: AgentRegistry = AgentDefinitions.known.registry
    ) {
        self.repositoryRoot = (repositoryRoot as NSString).standardizingPath
        self.locator = locator
        self.machine = machine
        self.files = files.serving(project: URL(filePath: self.repositoryRoot, directoryHint: .isDirectory))
        self.machineName = machineName
        worktreeFolders = WorktreeExcludes.folders(agents: agents)
        (events, sink) = AsyncStream.makeStream(of: LanguageServerEvent.self)
    }

    package func language(forFile path: String, firstLine: String) async -> String? {
        await registry().language(forPath: path, firstLine: firstLine)
    }

    package func availability(forFile path: String, in copy: String, firstLine: String) async
        -> LanguageServerAvailability
    {
        guard let resolved = try? await resolve(path, in: copy, firstLine: firstLine) else { return .unsupported }
        let program = resolved.spec.command[0]
        guard let executable = try? await machine.find([program]).programs[program] else {
            return .notInstalled(language: resolved.spec.language, message: missingMessage(resolved.spec))
        }
        return .available(language: resolved.spec.language, executable: executable)
    }

    package func session(forFile path: String, in copy: String, firstLine: String) async throws
        -> any LanguageServerSession
    {
        let (key, spec) = try await resolve(path, in: copy, firstLine: firstLine)
        while let server = live[key] {
            let alive = await server.isAlive()
            // Re-check after await: a stop may have taken the server away, or another caller replaced it.
            guard live[key] === server else { continue }
            if alive {
                markUsed(key)
                return server
            }
            live[key] = nil
            usage.removeAll { $0 == key }
            await server.stop()
        }
        if let pending = starting[key] {
            return try await pending.value
        }
        // No await from the checks above to here: a second request for the key waits for this start.
        serials += 1
        let server = LanguageServer(spec: spec, root: key.root, project: repositoryRoot, serial: serials) { [sink] in
            sink.yield($0)
        }
        let machine = machine
        let missing = missingMessage(spec)
        let serial = server.serial
        let start = Task { [sink] in
            let program = spec.command[0]
            // Asked at each start: a host that started again has another process.
            let found = try await machine.find([program])
            guard let executable = found.programs[program] else {
                sink.yield(.state(key, serial: serial, .notInstalled(message: missing)))
                throw LSPError.notInstalled(missing)
            }
            try await server.start(on: machine, executable: executable, processId: found.processId)
            return server
        }
        starting[key] = start
        defer {
            starting[key] = nil
            abandoned.remove(key)
        }
        let startedIn = generation
        let started = try await start.value
        // Re-check after await: stopAll() or stopServers(in:) may have run during the start, and the server they
        // could not see must not survive them.
        guard generation == startedIn, !abandoned.contains(key), !Task.isCancelled else {
            await started.stop()
            throw CancellationError()
        }
        live[key] = started
        markUsed(key)
        await evictLeastRecentlyUsed()
        return started
    }

    package func runningSession(forFile path: String, in copy: String, firstLine: String) async
        -> (any LanguageServerSession)?
    {
        guard let (key, _) = try? await resolve(path, in: copy, firstLine: firstLine), let server = live[key] else {
            return nil
        }
        let alive = await server.isAlive()
        return alive && live[key] === server ? server : nil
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

    package func stopServers(in copy: String) async {
        let folder = (copy as NSString).standardizingPath
        let inside = { (key: LanguageServerKey) in PathKey.isWithin(key.root, folder) }
        for (key, pending) in starting where inside(key) {
            abandoned.insert(key)
            pending.cancel()
        }
        let keys = live.keys.filter(inside)
        let servers = keys.compactMap { live.removeValue(forKey: $0) }
        usage.removeAll(where: inside)
        for server in servers {
            await server.stop()
        }
    }

    // MARK: - Resolution

    /// The words of a missing program: on this Mac, how to install it; on a server, where it is looked for.
    private func missingMessage(_ spec: LanguageServerSpec) -> String {
        guard let machineName else { return spec.notInstalledMessage }
        return spec.notFoundMessage(on: machineName)
    }

    private func resolve(_ path: String, in copy: String, firstLine: String) async throws -> (
        key: LanguageServerKey, spec: LanguageServerSpec
    ) {
        let registry = await registry()
        let copy = (copy as NSString).standardizingPath
        let file = path.hasPrefix("/") ? path : copy + "/" + path
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        let noServer = LSPError.noServer("no language server configured for \(ext.isEmpty ? name : "." + ext)")
        guard let language = registry.language(forPath: file, firstLine: firstLine) else { throw noServer }
        let search = try await machineSurroundings()
        let environment = locator.environment
        guard
            let probe = registry.spec(
                for: language,
                placeholders: search.placeholders(language: language, root: copy, environment: environment),
                worktreeFolders: worktreeFolders
            )
        else { throw noServer }
        let root = try await projectRoot(for: file, in: copy, spec: probe)
        // The spec is rebuilt for the found root: `${CACHE}` and `${ROOT}` are expanded in it, and
        // with the copy's root two subprojects would share one index between two processes.
        guard root != copy else { return (LanguageServerKey(language: language, root: root), probe) }
        guard
            let spec = registry.spec(
                for: language,
                placeholders: search.placeholders(language: language, root: root, environment: environment),
                worktreeFolders: worktreeFolders
            )
        else {
            throw noServer
        }
        return (LanguageServerKey(language: language, root: root), spec)
    }

    /// The machine's home and caches, asked once: they do not change for the machine's user.
    private func machineSurroundings() async throws -> LanguageServerSearch {
        if let surroundings { return surroundings }
        let found = try await machine.find([])
        surroundings = found
        return found
    }

    /// The project root for a file on the machine: the nearest folder above it with a root marker, never above
    /// the copy's root; a file of an installed dependency (`vendor/`, `node_modules/`) belongs to the project that
    /// installed it.
    private func projectRoot(for file: String, in copy: String, spec: LanguageServerSpec) async throws -> String {
        guard spec.rootsMode == .nearest, !spec.roots.isEmpty else { return copy }
        return try await machine.projectRoot(
            of: (file as NSString).standardizingPath,
            repositoryRoot: copy,
            markers: spec.roots,
            project: repositoryRoot
        )
    }

    private func registry() async -> LanguageServerRegistry {
        let user = await configFile(at: locator.userConfigPath, inRepository: false)
        let repository = await configFile(
            at: repositoryRoot + "/" + LanguageServerLocator.projectConfigPath,
            inRepository: true
        )
        return LanguageServerRegistry(levels: [BuiltInLanguageServers.file] + [user, repository].compactMap(\.self))
    }

    /// Reads a config level, re-reading only when the file changed; a broken file is skipped and logged.
    ///
    /// The user's file is this Mac's, the repository's is on its machine. A file inside the repository loses the
    /// fields that decide what runs; see `LanguageServerConfigFile.restrictedToRepository()`.
    private func configFile(at path: String, inRepository: Bool) async -> LanguageServerConfigFile? {
        let url = URL(filePath: path)
        let modified: Date?
        if inRepository {
            modified = try? await files.modificationDate(of: url)
        } else {
            modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }
        guard let modified else {
            configCache[path] = nil
            return nil
        }
        if let cached = configCache[path], cached.modified == modified { return cached.file }
        var file: LanguageServerConfigFile?
        do {
            let data = inRepository ? try await files.read(url) : try Data(contentsOf: url)
            file = try LanguageServerConfigFile(data: data)
            if inRepository, let parsed = file {
                let restricted = parsed.restrictedToRepository()
                file = restricted.file
                if !restricted.ignored.isEmpty {
                    let fields = restricted.ignored.joined(separator: ", ")
                    Self.log.notice(
                        "ignored \(fields) in a project's lsp.json: only the user's lsp.json may set them",
                        detail: path
                    )
                }
            }
        } catch {
            Self.log.error("ignoring an lsp.json", error: error, context: path)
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
