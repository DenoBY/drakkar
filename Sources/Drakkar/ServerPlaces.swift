import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarServices
import DrakkarState
import Foundation
import os

/// What the stores of servers' places are built over: the server's host for their git, workspaces, files and
/// sessions, and the attach broker for their terminals.
enum ServerPlaces {
    /// What a store of a place on `server` reads and changes there.
    ///
    /// - Parameters:
    ///   - server: The server, its client and home.
    ///   - locator: Where the editor's language servers are looked for, on the machine they run on.
    /// - Returns: The parts, every one through the server's host.
    static func parts(of server: ServerPlace, locator: LanguageServerLocator) -> MachineParts {
        let client = server.client
        let home = server.home
        let git = HostGitClient(client: client)
        let files = HostProjectFiles(client: client, failed: ThisMacHost.failed)
        let languageServers = HostLanguageServers(client: client)
        let settings = HostWorkspaceSettings(client: client)
        let maker = HostWorkspaceMaker(client: client)
        let worktrees = HostWorktrees(client: client)
        return MachineParts(
            git: git,
            worktrees: GitWorktreeManager(
                git: git,
                workspaceSettings: settings,
                maker: maker,
                scripts: maker,
                remover: maker,
                home: home
            ),
            sessions: HostSessionStore(client: client, failed: ThisMacHost.failed),
            folderWatcher: HostFolderWatcher(client: client),
            files: ThisMacHost.fileProbe(of: client),
            workspaceSettings: settings,
            agentFiles: HostAgentFiles(client: client),
            inventory: worktrees,
            occupancy: worktrees,
            leftBehind: worktrees,
            backlog: HostBacklogStorage(client: client, failed: ThisMacHost.failed),
            preferences: HostProjectPreferences(client: client, failed: ThisMacHost.failed),
            workspaceRuns: HostWorkspaceRunLog(client: client, failed: ThisMacHost.failed),
            screens: PlaceScreens(
                git: GitScreenServices(details: git, files: files),
                review: AppDelegate.makeReviewServices(thisMac: client),
                files: FilesServices(
                    files: files,
                    languageServers: { root in
                        LanguageServerPool(
                            repositoryRoot: root.path(percentEncoded: false),
                            locator: locator,
                            machine: languageServers,
                            files: files,
                            machineName: server.name
                        )
                    }
                )
            )
        )
    }
}

/// The terminals of servers' sessions in panes: each pane's surface runs `drakkar-remote attach`, which the broker
/// attaches to the session over the server's one connection.
///
/// The broker comes once the servers' private folder is ready (``use(_:)``); a pane opened before has no terminal.
actor AttachedTerminals: ServerTerminals {
    /// The helper in the app's bundle.
    private let helper: String
    /// The folder a surface starts in on this Mac: the session's own folder is on the server.
    private let directory: URL
    private var broker: AttachBroker?
    private static let log = Logger(subsystem: "dev.drakkar", category: "terminal")

    init(helper: String, directory: URL) {
        self.helper = helper
        self.directory = directory
    }

    /// The helper next to the app's own executable.
    static var bundledHelper: String {
        Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "drakkar-remote")
            .path(percentEncoded: false) ?? "drakkar-remote"
    }

    /// Starts `broker` and attaches the panes through it from now on.
    func use(_ broker: AttachBroker) async {
        do {
            try await broker.start()
            self.broker = broker
        } catch {
            Self.log.error("No terminals on servers this run: \(String(describing: error), privacy: .private)")
        }
    }

    /// Stops the broker, before the app quits; the helpers attached end with their surfaces.
    func stop() async {
        await broker?.stop()
        broker = nil
    }

    func attach(pane: UUID, to session: TerminalSessionID, on client: HostClient, size: TerminalSize) async
        -> PaneCommand?
    {
        guard let broker else { return nil }
        let name = pane.uuidString.lowercased()
        let token = await broker.register(name, AttachBroker.Pane(client: client, session: session))
        let arguments = [
            helper, "attach", "--socket", broker.socketPath, "--pane", name,
            "--cols", String(size.cols), "--rows", String(size.rows),
        ]
        return PaneCommand(
            command: arguments.map(Self.quoted).joined(separator: " "),
            directory: directory,
            environment: [attachTokenVariable: token]
        )
    }

    func release(pane: UUID) async {
        await broker?.remove(pane.uuidString.lowercased())
    }

    /// `value` in single quotes for the surface's shell.
    private static func quoted(_ value: String) -> String {
        "'" + value.replacing("'", with: "'\\''") + "'"
    }
}

/// What this Mac last knew of each server, in `machines/<host id>/cache.json` of the data folder.
actor FileMachineCache: MachineCacheStoring {
    private let folder: URL
    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")

    /// - Parameter folder: Drakkar's data folder.
    init(folder: AppSupportFolder) {
        self.folder = folder.url.appending(path: "machines", directoryHint: .isDirectory)
    }

    func load(_ host: HostID) -> MachineCache? {
        guard let url = url(of: host), let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(MachineCache.self, from: data)
        } catch {
            // Only a copy: the server's answer makes a new one.
            Self.log.error("A server's cache does not read: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    func save(_ cache: MachineCache, for host: HostID) {
        guard let url = url(of: host) else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(cache)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            Self.log.error("A server's cache not written: \(String(describing: error), privacy: .private)")
        }
    }

    /// The cache of `host`; `nil` for an id that is no plain folder name.
    private func url(of host: HostID) -> URL? {
        let name = host.rawValue
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else { return nil }
        return folder.appending(path: name, directoryHint: .isDirectory).appending(path: "cache.json")
    }
}
