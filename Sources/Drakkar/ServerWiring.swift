import AppKit
import DrakkarCore
import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarServices
import DrakkarState
import DrakkarUI

/// The servers of the machine list as the app builds them: the system ssh with the app's private folder and
/// askpass, the `drakkar-host` binaries in the app, and this Mac's side of a setup.
@MainActor
struct ServerWiring {
    let machines: ServerMachines
    /// Add <project> to <server>.
    let places: PlaceSheets
    /// The folder of Drakkar's own control sockets and askpass.
    let directory: PrivateDirectory
    let askpass: AskpassServer
    /// Where the helpers of the panes on servers dial in, in the private folder; not started yet.
    let broker: AttachBroker
    /// The machine labels of the servers' places in the windows.
    let placeMarks: PlaceMarks
    /// The machine of the Scratch window.
    let scratch: ScratchMachines

    private static let log = DrakkarLog(.machines)

    /// Builds the machine list over the machines of `store`.
    ///
    /// - Parameters:
    ///   - store: The app's store; its ``MachineStore`` keeps the servers.
    ///   - build: This build, the one the servers' hosts run.
    ///   - environment: The launch: its data folder keeps the machine list and names the private folder; its Claude
    ///     Code folder gives a setup the instructions.
    ///   - git: This Mac's git, which reads the projects' origins.
    ///   - show: Shows a card of the machine screens.
    /// - Returns: The machine list; `nil` when ssh has no private folder to work in.
    static func make(
        store: AppStore,
        build: String,
        environment: LaunchEnvironment,
        git: HostGitClient,
        show: @escaping (MachineCard) -> Void
    ) -> ServerWiring? {
        let folder = environment.folder
        let directory: PrivateDirectory
        let askpass: AskpassServer
        do throws(SSHError) {
            directory = try PrivateDirectory.prepare(privateFolder(of: folder))
            askpass = try AskpassServer.start(in: directory)
        } catch {
            log.error("No servers this run: ssh has no private folder", error: error)
            return nil
        }
        let options = sshOptions()
        guard let command = try? RemoteCommand.hostProxy(build: build) else {
            log.error("No servers this run: the build \(build) names no host folder")
            return nil
        }
        let binaries = HostBinaries(folder: Bundle.main.resourceURL?.path(percentEncoded: false) ?? "", build: build)
        let facts = MacSetupFacts(home: environment.home, runner: SystemProcessRunner())
        let claude = environment.claudeHome
        let places = PlaceSheets(app: store)
        // Through the store's queue of each server: what the host keeps is the last change sent.
        let giveProxy: @Sendable (String, HostClient) async -> Void = { @MainActor [weak store] name, client in
            await store?.agentProxy?.give(name, through: client)
        }
        var kit = ServerKit(
            build: build,
            makeSession: { target, keyFile, prompts throws(SSHTargetError) in
                SSHConnection(
                    target: try SSHTarget(target, keyFile: keyFile),
                    command: command,
                    options: options,
                    directory: directory,
                    askpass: askpass,
                    prompts: prompts
                )
            },
            makeInstaller: { shell in HostInstaller(shell: shell, binaries: binaries) },
            systemEvents: MacSystemEvents(),
            sshHosts: { await SSHConfigHosts.read(options) },
            publicKey: { try facts.publicKey() },
            pickKeyFile: { await pickKeyFile(in: environment.home.appending(path: ".ssh")) },
            mac: { [weak store] in
                // git config outside a repository is the user's own, as the commits of a new clone take it.
                let home = environment.home
                let known = await store?.projectsWithOrigins() ?? []
                return MacSide(
                    claudeVersion: await facts.claudeVersion(),
                    instructions: { try await claude.instructionFiles() },
                    settings: { try await claude.settings() },
                    giveProxy: giveProxy,
                    origins: GitHostings.origins(of: known),
                    projects: places.setupChoices(of: known),
                    commitName: (try? await git.userName(in: home)) ?? "",
                    commitEmail: (try? await git.userEmail(in: home)) ?? ""
                )
            },
            show: show,
            notify: { [weak store] summary in store?.tellAway(summary) }
        )
        kit.publicKeyPath = MacSetupFacts.publicKeyPath
        kit.tell = { [weak store] notice in store?.post(notice) }
        kit.macClaudeVersion = { await facts.claudeVersion() }
        kit.placedOrigins = { [weak store] host in await store?.placedOrigins(on: host) ?? [] }
        kit.activities = store.activities
        let machines = ServerMachines(
            store: store.machines,
            thisMac: MachineSummary(name: "This Mac", address: ThisMacFacts.listLine(model: nil), kind: .thisMac),
            kit: kit
        )
        let thisMacHost = store.machines.thisMac.client
        Task { [weak machines] in
            let (detail, model) = await ThisMacFacts.detail(facts, host: thisMacHost)
            machines?.thisMacFacts = detail
            machines?.model.thisMac.address = ThisMacFacts.listLine(model: model)
        }
        machines.bell.onRowBegan = { [weak store] row in store.flatMap { MachineNews.tell(row, in: $0) } }
        machines.bell.onRowGone = { [weak store] id in store?.withdrawMachineNotice(id) }
        store.onSessionsEndedWithMachine = { [weak store] host, panes, at in
            guard let store else { return }
            MachineNews.tellRestart(of: host, panes: panes, at: at, in: store)
        }
        places.attach(to: machines)
        places.frontNoticeWindow = {
            switch NSApp.keyWindow?.windowController {
            case is SettingsWindowController: .settings
            case is WelcomeWindowController: .welcome
            default: nil
            }
        }
        machines.connectionsSync = store.connectionsSync
        store.agentProxy?.onServerProxyChange = { [weak machines] name in machines?.proxyChanged(of: name) }
        machines.agentProxy = store.agentProxy
        store.hostNotices.onAway = { [weak machines] host, summary in machines?.cameBack(host: host, summary) }
        store.hostNotices.onNotices = { [weak machines] host, posted, dismissed in
            machines?.noticesChanged(of: host, posted: posted, dismissed: dismissed)
        }
        let placeMarks = PlaceMarks(app: store, machines: machines)
        placeMarks.start()
        store.machines.keepServers(in: FileMachineList(folder: folder)) { [weak machines] saved, client in
            machines?.link(for: saved, client: client) ?? ServerMachines.noLink(named: saved.name)
        }
        return ServerWiring(
            machines: machines,
            places: places,
            directory: directory,
            askpass: askpass,
            broker: AttachBroker(socketPath: directory.path + "/" + attachSocketName),
            placeMarks: placeMarks,
            scratch: ScratchMachines(app: store, machines: machines)
        )
    }

    /// The attach broker's socket in the private folder: short, as the folder's path is near the limit of `sun_path`.
    private static let attachSocketName = "attach"

    /// The private folder of ssh for the data folder `folder`: one per data folder, so a scenario's launch never
    /// shares the user's.
    static func privateFolder(of folder: AppSupportFolder) -> String {
        PrivateDirectory.defaultPath(forDataFolder: folder.url.path(percentEncoded: false))
    }

    /// Closes the ssh masters an earlier Drakkar of this data folder left signed in; call it before any machine
    /// connects.
    func closeLeftBehind() async {
        await LeftBehindControls.close(in: directory)
    }

    /// Closes the cards of the machine screens and the ssh of a server not added yet, before the app quits; the
    /// store's own stop closes the servers' links.
    func stop() async {
        await machines.closeCards()
    }

    /// Stops askpass and removes the private folder once the store stopped the servers' links: a master that did not
    /// exit keeps the folder, for the next launch to close.
    func leave() async {
        await askpass.stop()
        directory.removeIfEmpty()
    }

    /// The system ssh with the user's config; a debug build takes another config from `DRAKKAR_SSH_CONFIG`, so a
    /// check against a test server keeps its host keys out of `~/.ssh`.
    private static func sshOptions() -> SSHOptions {
        var options = SSHOptions()
        #if DEBUG
            if let config = ProcessInfo.processInfo.environment["DRAKKAR_SSH_CONFIG"], !config.isEmpty {
                options.configFile = config
            }
        #endif
        return options
    }

    /// Asks the user for a key file, starting in `~/.ssh`.
    private static func pickKeyFile(in folder: URL) async -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FinderPaths.panelStart(folder)
        panel.prompt = "Use This Key"
        guard await panel.begin() == .OK else { return nil }
        return panel.url?.path(percentEncoded: false)
    }
}
