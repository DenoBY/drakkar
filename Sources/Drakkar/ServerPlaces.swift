import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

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
            fetcher: RepositoryFetcher(git: git),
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
            workspaceFiles: LocalWorkspaceFileTools(git: git, settings: settings),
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
