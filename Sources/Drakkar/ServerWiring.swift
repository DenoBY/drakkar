import AppKit
import DrakkarCore
import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarServices
import DrakkarState
import DrakkarUI
import os

/// The servers of the machine list as the app builds them: the system ssh with the app's private folder and
/// askpass, the `drakkar-host` binaries in the app, and this Mac's side of a setup.
@MainActor
struct ServerWiring {
    let machines: ServerMachines
    /// The folder of Drakkar's own control sockets and askpass.
    let directory: PrivateDirectory

    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")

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
            directory = try PrivateDirectory.prepare(
                PrivateDirectory.defaultPath(forDataFolder: folder.url.path(percentEncoded: false))
            )
            askpass = try AskpassServer.start(in: directory)
        } catch {
            log.error("No servers this run: ssh has no private folder: \(String(describing: error), privacy: .public)")
            return nil
        }
        let options = sshOptions()
        guard let command = try? RemoteCommand.hostProxy(build: build) else {
            log.error("No servers this run: the build \(build, privacy: .public) names no host folder")
            return nil
        }
        let binaries = HostBinaries(folder: Bundle.main.resourceURL?.path(percentEncoded: false) ?? "", build: build)
        let home = NSHomeDirectory()
        let publicKeyPath = "~/.ssh/id_ed25519.pub"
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
            // Read only: Drakkar never writes the user's ~/.ssh.
            publicKey: { try String(contentsOfFile: home + "/.ssh/id_ed25519.pub", encoding: .utf8) },
            pickKeyFile: { await pickKeyFile(in: home + "/.ssh") },
            mac: { await macSide(store: store, environment: environment, git: git) },
            show: show,
            notify: { [weak store] summary in
                let (title, body) = summary.systemNotification
                store?.notifyAway(title: title, body: body, waiting: summary.waiting > 0)
            }
        )
        kit.publicKeyPath = publicKeyPath
        let machines = ServerMachines(
            store: store.machines,
            thisMac: MachineSummary(
                name: "This Mac",
                address: Host.current().localizedName ?? "Mac",
                kind: .thisMac
            ),
            kit: kit
        )
        store.machines.keepServers(in: FileMachineList(folder: folder)) { [weak machines] saved, client in
            machines?.link(for: saved, client: client) ?? ServerMachines.noLink(named: saved.name)
        }
        return ServerWiring(machines: machines, directory: directory)
    }

    /// Closes the ssh masters an earlier Drakkar of this data folder left signed in; call it before any machine
    /// connects.
    func closeLeftBehind() async {
        await LeftBehindControls.close(in: directory)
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
    private static func pickKeyFile(in folder: String) async -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(filePath: folder, directoryHint: .isDirectory)
        panel.prompt = "Use This Key"
        guard await panel.begin() == .OK else { return nil }
        return panel.url?.path(percentEncoded: false)
    }

    /// What a setup takes from this Mac: its Claude Code version, its instructions and `settings.json` (read
    /// only), its projects' origins and its commits' name and email.
    private static func macSide(store: AppStore, environment: LaunchEnvironment, git: HostGitClient) async -> MacSide {
        let runner = SystemProcessRunner()
        let locator = LoginShellClaudeLocator(runner: runner)
        var version: ClaudeVersion?
        if case .found(let program) = await locator.locate(configuredPath: nil) {
            version = await locator.version(of: program).flatMap(ClaudeVersion.init)
        }
        var origins: [String] = []
        for root in Set(store.projects.map(\.project.root)) {
            if let origin = try? await git.remoteURL(name: "origin", in: root), !origins.contains(origin) {
                origins.append(origin)
            }
        }
        let claude = environment.claudeHome
        return MacSide(
            claudeVersion: version,
            instructions: { try await claude.instructionFiles() },
            settings: { try await claude.settings() },
            origins: origins,
            commitName: await gitConfig("user.name", runner: runner),
            commitEmail: await gitConfig("user.email", runner: runner)
        )
    }

    private static func gitConfig(_ key: String, runner: SystemProcessRunner) async -> String {
        let request = ProcessRequest(executable: "/usr/bin/git", arguments: ["config", "--global", "--get", key])
        guard let result = try? await runner.run(request), result.status == 0 else { return "" }
        return (String(bytes: result.stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
