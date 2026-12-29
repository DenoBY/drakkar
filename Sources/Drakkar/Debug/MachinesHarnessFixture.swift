#if DEBUG
import AppKit
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Sample machines for the harness states of the machine screens: this Mac, `dev-1` online, `home-server`
/// offline since 14:02, `dev-2` with its sign-in expired, `dev-3` updating; Connect a server to `dev-4` and its
/// setup.
///
/// States (`DRAKKAR_HARNESS=app`): machines-welcome, -welcome-none (no server yet), -welcome-filter (dev-1's
/// projects); machines-connect-<pick, empty, connecting, hostkey, code, nokey, nokey-shown, nokey-password,
/// nokey-wrong, nokey-missing, nokey-added, unreachable, notlinux>; machines-setup-<req, req-block, req-password,
/// req-running, req-fixed, req-failed, req-agents (Claude and Codex to choose from), install, signin, signin-signed,
/// signin-token, signin-failed, signin-codex (its code), signin-codex-refused (OpenAI's 403), git, project,
/// done, loading, loading-failed, card-git, card-signin, card-commits, card-project, card-fix (the cards of one task
/// the links of a server's page open)>; machines-reconnect-<password, code, jump, refused> (Connect a server of a saved server whose ssh asks);
/// The proxy states (machines-setup-req-proxy…, settings-proxy…) — ``ProxyHarnessFixture``.
/// settings-machines-<dev, left (setup card not ended, no key, no project yet, host restarting), home, dev2, dev3, dev4 (setup not finished),
/// codex (dev-1 with Claude and Codex), codex-expired (the Codex sign-in there), codex-missing (Codex not installed),
/// codex-refused (OpenAI refuses dev-1), newer (dev-1 runs a newer Drakkar than this Mac), mac, empty, remove, remove-stopping, remove-failed, remove-offline,
/// remove-shared (both ticked, dev-1's home shared with 2 other servers)>. `DRAKKAR_HARNESS=window` with nw-machines, -menu, -dev, -only: New
/// workspace of a project on this Mac and dev-1.
@MainActor
enum MachinesHarnessFixture {
    static let thisMac = MachineSummary(name: "This Mac", address: "MacBook Pro · always on", kind: .thisMac)
    static let dev1 = MachineSummary(name: "dev-1", address: "deploy@10.0.4.12")
    static let home = MachineSummary(
        name: "home-server",
        address: "deno@home-server.local",
        health: .offline(since: "14:02")
    )
    static let dev2 = MachineSummary(
        name: "dev-2",
        address: "deno@dev-2.example.net",
        health: .failed(.signInExpired([.claude]))
    )
    static let dev3 = MachineSummary(name: "dev-3", address: "deno@dev-3.example.net", health: .updating)
    static let dev4 = MachineSummary(
        name: "dev-4",
        address: "deploy@dev-4.example.net",
        health: .attention(.setupUnfinished)
    )

    /// backend, a project that lives only on dev-1.
    static let backend = Project(
        root: URL(filePath: "/home/deploy/srv/backend/", directoryHint: .isDirectory),
        lastOpened: Date(),
        rootHost: HostID(rawValue: "dev-1-host")
    )

    /// The machines of `state`; the projects under `~/Projects` named `drakkar`, `Primrose` and `apex_lap` have
    /// server places; backend lives only on dev-1.
    static func machines(for state: String, projects: URL) -> MachinesModel {
        let dev1 = dev1(for: state)
        var servers = state.hasSuffix("-none") || state.hasSuffix("-empty") ? [] : [dev1, home, dev2, dev3]
        if state == "settings-machines-dev4" { servers.insert(dev4, at: 1) }
        let model = MachinesModel(thisMac: thisMac, servers: servers, details: details(for: state))
        model.delegate = LoggedMachineActions.shared
        if !servers.isEmpty {
            let folder = { (name: String) in projects.appending(path: name, directoryHint: .isDirectory) }
            model.places = [
                folder("drakkar"): [MachinePlace(machine: dev1, path: "~/projects/drakkar")],
                folder("Primrose"): [MachinePlace(machine: home, path: "~/website")],
                folder("apex_lap"): [MachinePlace(machine: dev1, path: "~/srv/apex_lap")],
                backend.root.standardizedFileURL: [MachinePlace(machine: dev1, path: "~/srv/backend")],
            ]
            model.serverOnly[backend.root.standardizedFileURL] = ServerOnlyProject(name: "backend", machine: "dev-1")
        }
        if state.hasSuffix("-filter") { model.welcomeFilter = dev1.name }
        switch state {
        case "settings-machines-home": model.selected = home.name
        case "settings-machines-dev2": model.selected = dev2.name
        case "settings-machines-dev3": model.selected = dev3.name
        case "settings-machines-mac": model.selected = thisMac.name
        case "settings-machines-dev4": model.selected = dev4.name
        case "settings-machines-remove", "settings-machines-remove-stopping", "settings-machines-remove-failed",
            "settings-machines-remove-offline", "settings-machines-remove-shared":
            model.selected = dev1.name
            // A host stops or failed to only once Stop drakkar-host was ticked.
            let stops = state != "settings-machines-remove"
            let deletes = state == "settings-machines-remove-shared"
            model.askToRemove(dev1.name, ticking: RemoveMachineChoice(stopHost: stops, deleteHostFolder: deletes))
            model.removal = removal(for: state)
        default: model.selected = servers.isEmpty ? nil : dev1.name
        }
        return model
    }

    private static func dev1(for state: String) -> MachineSummary {
        var machine = dev1
        if state == "settings-machines-codex-expired" { machine.health = .attention(.signInExpired([.codex])) }
        if state == "settings-machines-newer" {
            machine.health = .failed(.serverIsNewer(NewerServer(server: "0.13.0", mac: "0.12.1")))
        }
        return machine
    }

    /// How Remove machine of dev-1 goes in `state`: stopping its host, or it did not stop.
    private static func removal(for state: String) -> MachineRemoval? {
        switch state {
        case "settings-machines-remove-stopping": .stopping
        case "settings-machines-remove-failed": .stopFailed(.dropped)
        case "settings-machines-remove-offline": .stopFailed(.stayedOffline(seconds: 20))
        default: nil
        }
    }

    private static let logger = DrakkarLog(.app)

    /// The details of `state`: `settings-machines-left` has dev-1 with its setup card not ended, without a key or a
    /// project and its host restarting, for Setup not finished, No key yet and `restarting…` on the host's line;
    /// `settings-machines-remove-shared` has dev-1's home shared with 2 other servers.
    private static func details(for state: String) -> [String: MachineDetail] {
        var details = details
        if state == "settings-machines-remove-shared" { details[dev1.name]?.homeSharedWith = 2 }
        if state == "settings-machines-left" {
            details[dev1.name]?.setupCardDone = false
            details[dev1.name]?.git = .noKey
            details[dev1.name]?.projects = []
            details[dev1.name]?.restarting = true
        }
        if state.hasPrefix("settings-machines-codex") {
            details[dev1.name]?.offeredAgents = [.claude, .codex]
            details[dev1.name]?.agents[.claude] = MachineAgentFacts(
                version: "2.1.97",
                sameAsThisMac: true,
                signIn: SignInFacts(method: .account, account: "deno@example.com")
            )
            details[dev1.name]?.agents[.codex] = codex(for: state)
            if state != "settings-machines-codex-missing" {
                details[dev1.name]?.sync?.instructed = [.claude, .codex]
            }
        }
        return details
    }

    private static func codex(for state: String) -> MachineAgentFacts {
        guard state != "settings-machines-codex-missing" else { return MachineAgentFacts(isMissing: true) }
        let expiredOn = state == "settings-machines-codex-expired" ? "24 Dec" : nil
        return MachineAgentFacts(
            version: "0.180.0",
            sameAsThisMac: true,
            signIn: SignInFacts(method: .account, account: "deno@example.com", expiredOn: expiredOn)
        )
    }

    private static var details: [String: MachineDetail] {
        var dev1 = MachineDetail()
        dev1.system = "Ubuntu 24.04"
        dev1.architecture = "x86_64"
        dev1.port = 22
        dev1.fromSSHConfig = true
        dev1.hostVersion = "0.1.0 (1842)"
        dev1.uptime = "3 days"
        dev1.workingAgents = 2
        dev1.connectedFor = "3 days"
        dev1.timeZone = "Etc/UTC"
        dev1.agents[.claude] = MachineAgentFacts(
            version: "2.1.96",
            updatingTo: "2.1.97",
            signIn: SignInFacts(method: .account, account: "deno@example.com")
        )
        dev1.git = GitFacts()
        dev1.commits = "Novak.J · deno@example.com"
        dev1.projects = [
            MachineProject(
                name: "drakkar",
                path: "~/projects/drakkar",
                workspaces: 2,
                root: URL(filePath: "/Users/me/Projects/drakkar")
            ),
            // Not open: dimmed, without its workspaces.
            MachineProject(
                name: "backend",
                path: "~/srv/backend",
                workspaces: nil,
                root: URL(filePath: "/Users/me/Projects/backend")
            ),
            MachineProject(
                name: "sundial",
                path: "~/srv/sundial",
                workspaces: nil,
                root: URL(filePath: "/Users/me/Projects/sundial")
            ),
        ]
        dev1.sync = SyncFacts(connections: true, synced: 5, instructions: true, instructed: [.claude])
        dev1.setupCardDone = true

        var home = MachineDetail()
        home.architecture = "aarch64"
        home.hostVersion = "0.1.0 (1842)"
        home.asOf = "14:02"
        home.lastError = "ssh: connect to host home-server.local port 22: Operation timed out."
        home.agents[.claude] = MachineAgentFacts(signIn: SignInFacts(method: .token, until: "3 Sep 2027"))
        home.sync = SyncFacts(connections: true, instructions: true, instructed: [.claude])
        home.projects = [MachineProject(name: "website", path: "~/website", workspaces: 1)]

        var dev2 = MachineDetail()
        dev2.system = "Debian 12"
        dev2.architecture = "x86_64"
        dev2.hostVersion = "0.1.0 (1842)"
        dev2.uptime = "12 days"
        dev2.agents[.claude] = MachineAgentFacts(
            signIn: SignInFacts(method: .account, account: "deno@example.com", expiredOn: "6 Nov")
        )
        dev2.git = GitFacts(unreachableOrigin: "gitlab.com:acme/api")

        var dev3 = MachineDetail()
        dev3.system = "Alpine 3.20"
        dev3.architecture = "aarch64"
        dev3.hostVersion = "0.1.0 (1842)"
        dev3.updating = HostUpdate(from: "0.1.0", to: "0.2.0", share: 0.68)
        dev3.agents[.claude] = MachineAgentFacts(signIn: SignInFacts(method: .token, daysLeft: 12))
        dev3.noSystemd = true

        var dev4 = MachineDetail()
        dev4.system = "Ubuntu 24.04"
        dev4.architecture = "x86_64"
        dev4.port = 22
        dev4.fromSSHConfig = true
        dev4.hostVersion = "0.1.0 (1842)"
        dev4.uptime = "2 hours"
        dev4.agents[.claude] = MachineAgentFacts(version: "2.1.96")
        dev4.git = .noKey
        dev4.setupStep = .signIn(.claude)

        var mac = MachineDetail()
        mac.system = "macOS 27"
        mac.architecture = "arm64"
        mac.hostVersion = "0.1.0 (1842)"
        mac.agents[.claude] = MachineAgentFacts(version: "2.1.89", ownPath: "~/.local/bin")
        mac.projects = (1...6).map { MachineProject(name: "p\($0)", path: "", workspaces: 0) }

        return [
            Self.dev1.name: dev1, Self.home.name: home, Self.dev2.name: dev2, Self.dev3.name: dev3,
            Self.dev4.name: dev4, thisMac.name: mac,
        ]
    }

    // MARK: - Connect a server

    /// Connect a server of a saved server whose ssh asks a question, at the question `state` names.
    static func reconnect(for state: String, connector: SampleConnector) -> ConnectServerModel {
        let stage = state.replacing("machines-reconnect-", with: "")
        let jump = stage == "jump"
        let target =
            jump
            ? ConnectTarget(name: "dev-5", address: "deno@10.0.4.15", configHost: "dev-5")
            : ConnectTarget(name: "dev-1", address: "deploy@10.0.4.12", configHost: "dev-1")
        let model = ConnectServerModel(reconnecting: target, jump: jump ? "jump" : nil, connector: connector) {}
        switch stage {
        case "code": model.asks("(deploy@10.0.4.12) Verification code:")
        case "jump":
            model.asks(
                "deno@jump.example.net's password:",
                note: "dev-5 is reached through jump, so Drakkar shows each question of ssh as ssh asks it and fills "
                    + "nothing in itself."
            )
        case "refused":
            model.asks(
                "deploy@10.0.4.12's password:",
                note: "Asked once: Drakkar gives it to ssh whenever this connection asks for it, then forgets it.",
                refusal: "Permission denied: deploy@10.0.4.12 did not take the password."
            )
        default:
            model.asks(
                "deploy@10.0.4.12's password:",
                note: "Asked once: Drakkar gives it to ssh whenever this connection asks for it, then forgets it."
            )
        }
        return model
    }

    /// Connect a server in the stage `state` names, its connection a stand-in that answers nothing.
    static func connect(for state: String, connector: SampleConnector) -> ConnectServerModel {
        let stage = state.replacing("machines-connect-", with: "")
        let hosts =
            stage == "empty"
            ? []
            : [
                SSHHostChoice(name: "dev-1", address: "deploy@10.0.4.12", isAdded: true),
                SSHHostChoice(name: "dev-4", address: "deploy@dev-4.example.net"),
                SSHHostChoice(name: "dev-5", address: "deno@10.0.4.15", jump: "jump"),
            ]
        let model = ConnectServerModel(hosts: hosts, connector: connector, connected: { _ in }, closed: {})
        if stage == "pick" {
            model.query = "dev"
            model.queryChanged()
        }
        guard stage != "pick", stage != "empty" else { return model }
        model.confirm()
        tell(model, stage)
        return model
    }

    /// What the connection tells in the stage named `stage`.
    private static func tell(_ model: ConnectServerModel, _ stage: String) {
        if stage.hasPrefix("nokey") {
            lacksKey(model, stage)
            return
        }
        switch stage {
        case "connecting": model.reached(.ssh)
        case "hostkey":
            model.asksHostKey(type: "ED25519", fingerprint: "SHA256:Qm3uX0h2tq9Yv8kHc1JZbE7pR4sWf6nL0aDk2Gv9k9Q")
        case "code": model.asks("(deploy@dev-4.example.net) Verification code:")
        case "unreachable": model.unreachable("ssh: connect to host dev-4.example.net port 22: Operation timed out.")
        case "notlinux": model.notLinux("macOS (Darwin arm64)")
        default: break
        }
    }

    /// The server knows no key of this Mac, in the stage of adding it `stage` names.
    private static func lacksKey(_ model: ConnectServerModel, _ stage: String) {
        model.lacksKey()
        switch stage {
        case "nokey-shown": model.toggleCommands()
        case "nokey-password": model.confirm()
        case "nokey-wrong":
            model.confirm()
            model.keyNotAdded("Permission denied: deploy@dev-4.example.net did not take the password.")
        case "nokey-missing": model.lacksPublicKey()
        case "nokey-added": model.keyAdded()
        default: break
        }
    }

    // MARK: - Setup

    /// The setup's card of `dev-4` up before its setup came: loading, or failed with `-failed`.
    static func opening(for state: String) -> MachineSetupOpening {
        let opening = MachineSetupOpening(
            machine: "dev-4",
            subtitle: "deploy@dev-4.example.net",
            delegate: QuietSetupOpening.shared
        )
        if state.hasSuffix("-failed") {
            opening.failed("ssh: connect to host dev-4.example.net port 22: Connection refused")
        }
        return opening
    }

    /// The setup of `dev-4` at the step `state` names.
    static func setup(for state: String, setting: SampleSetting) -> MachineSetupModel {
        let step = state.replacing("machines-setup-", with: "")
        let model = MachineSetupModel(
            machine: "dev-4",
            subtitle: "deploy@dev-4.example.net · Ubuntu 24.04 · x86_64",
            requirements: requirements(blocking: step == "req-block"),
            agents: step == "req-agents" || step.hasPrefix("signin-codex") ? [.claude, .codex] : [.claude],
            setting: setting
        )
        fill(model, installing: step == "install")
        if let task = task(of: step) {
            model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "deno@example.com", method: .account)
            model.accessChecked("github.com", .fetchAndPush)
            model.accessChecked("gitlab.com", .denied("Permission denied (publickey)"))
            model.projectsThere = ["backend"]
            model.openCard(task)
        } else if step.hasPrefix("req") {
            fix(model, step)
        } else {
            walk(model, to: step)
        }
        return model
    }

    /// The card of one task a `card-…` state shows.
    private static func task(of step: String) -> SetupTask? {
        switch step {
        case "card-git": .gitAccess
        case "card-signin": .signIn(.claude)
        case "card-commits": .commits
        case "card-project": .addProject
        case "card-fix": .fix(.sandbox)
        default: nil
        }
    }

    private static func requirements(blocking: Bool) -> [ServerRequirement] {
        var requirements = [
            ServerRequirement(.system, .met, title: "Linux x86_64", detail: "Ubuntu 24.04"),
            ServerRequirement(.disk, .met, title: "Disk space in ~", detail: "41 GB free"),
            blocking
                ? ServerRequirement(
                    .memory,
                    .warning,
                    title: "Memory: 2 GB — Claude Code needs 4 GB",
                    detail: "2 GB",
                    why: ("Memory.", "Claude Code may stop on a server with less.")
                )
                : ServerRequirement(.memory, .met, title: "Memory", detail: "8 GB"),
            ServerRequirement(.tools, .met, title: "git, bash, curl", detail: "git 2.43"),
            ServerRequirement(
                .linger,
                .warning,
                title: "Linger is off",
                detail: "agents stop when you log out",
                why: (
                    "Linger.", "Without it, systemd stops drakkar-host and its agents when you log out of the server."
                ),
                command: "sudo loginctl enable-linger deploy",
                fixedTitle: "Linger is on"
            ),
            ServerRequirement(
                .sandbox,
                .warning,
                title: "Sandbox for commands: bubblewrap is missing",
                detail: "automations with commands",
                why: (
                    "Sandbox for commands.",
                    "Automations run their commands in bubblewrap. Without it automations with commands don't start; "
                        + "tabs work."
                ),
                command: "sudo apt-get update && sudo apt-get install -y bubblewrap",
                fixedTitle: "Sandbox for commands works"
            ),
        ]
        if blocking {
            requirements.removeAll { $0.kind == .sandbox }
            requirements.append(
                ServerRequirement(
                    .installTools,
                    .blocking,
                    title: "gzip and sha256sum are missing",
                    detail: "the install runs them",
                    command: "sudo apt-get update && sudo apt-get install -y gzip coreutils",
                    fixedTitle: "gzip and sha256sum are there"
                )
            )
        }
        return requirements
    }

    /// What the server tells of the install, the sign-in, git and the projects.
    private static func fill(_ model: MachineSetupModel, installing: Bool) {
        model.installItems = [
            InstallItem("Install Drakkar on the server", detail: "0.1.0", progress: .done),
            InstallItem("Start Drakkar on the server", detail: "keeps running after you log out", progress: .done),
            InstallItem("Install Claude Code 2.1.89", progress: installing ? .running(0.62) : .done, agent: .claude),
        ]
        if model.agents.contains(.codex) {
            model.installItems.append(InstallItem("Install Codex 0.180.0", progress: .done, agent: .codex))
        }
        model.signIn(of: .claude)?.page = "https://claude.ai/oauth/authorize?code=true&client_id=9d1c…&state=Xk2p"
        model.serverKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGk2…r7Qw drakkar@dev-4"
        model.hostings = [
            GitHosting(
                host: "github.com",
                keysPage: "https://github.com/settings/keys",
                projects: ["drakkar", "meridian"]
            ),
            GitHosting(
                host: "gitlab.com",
                keysPage: "https://gitlab.com/-/user_settings/ssh_keys",
                projects: ["drakkar"]
            ),
            GitHosting(host: "git.auction-house.ru:2222", projects: ["drakkar"]),
            GitHosting(
                host: "bitbucket.org",
                keysPage: "https://bitbucket.org/account/settings/ssh-keys/",
                projects: ["gb2b", "xyz-shop"]
            ),
        ]
        model.commitName = "Novak.J"
        model.commitEmail = "deno@example.com"
        model.projects = [
            SetupProjectChoice(
                name: "drakkar",
                origin: "github.com:DenoBY/drakkar",
                note: "Clone from origin into ~/projects/drakkar. Its Backlog and shared settings come along."
            ),
            SetupProjectChoice(name: "backend", origin: "gitlab.com:acme/backend", note: "Open on this Mac."),
            SetupProjectChoice(name: "apex_lap", origin: "github.com:DenoBY/apex_lap", note: ""),
        ]
        model.pickedProject = "drakkar"
    }

    /// The fix of linger in the state `step` names.
    private static func fix(_ model: MachineSetupModel, _ step: String) {
        switch step {
        case "req-password": model.askToFix(.linger)
        case "req-running":
            model.askToFix(.linger)
            model.sudoPassword = "secret"
            model.runFix(.linger)
        case "req-fixed": model.fixed(.linger)
        case "req-failed":
            model.fixed(.linger, failure: "deploy is not in the sudoers file. This incident will be reported.")
        default: break
        }
    }

    /// Goes through the steps up to the one `step` names, as the user and the server would.
    private static func walk(_ model: MachineSetupModel, to step: String) {
        model.confirm()
        guard step != "install" else { return }
        model.confirm()
        let account = AgentSignedIn(account: "deno@example.com", method: .account)
        if step.hasPrefix("signin-codex") {
            model.signedIn(.claude, account)
            model.confirm()
            signInCodex(model, isRefused: step == "signin-codex-refused")
            return
        }
        if step.hasPrefix("signin") {
            if step == "signin-signed" { model.signIn(of: .claude)?.signedIn = account }
            if step == "signin-token" { model.signIn(of: .claude)?.method = .token }
            if step == "signin-failed" {
                model.signInFailed(
                    .claude,
                    .words("OAuth error: Invalid code. Please make sure the full code was copied.")
                )
            }
            return
        }
        model.signedIn(.claude, account)
        model.confirm()
        model.accessChecked("github.com", .fetchAndPush)
        model.accessChecked("gitlab.com", .denied("Permission denied (publickey)"))
        guard step != "git" else { return }
        model.confirm()
        guard step != "project" else { return }
        model.placed("drakkar", path: "~/projects/drakkar")
    }

    private static func signInCodex(_ model: MachineSetupModel, isRefused: Bool) {
        guard !isRefused else {
            model.signInFailed(.codex, .refusedServer("OpenAI refused this server (403)"))
            return
        }
        model.signIn(of: .codex)?.code = AgentSignInCode(
            "WXYZ-12345",
            page: "https://auth.openai.com/codex/device",
            expiresAt: Date(timeIntervalSinceNow: 14 * 60 + 30)
        )
    }

    // MARK: - New workspace

    /// The machines of a project on this Mac and dev-1, as New workspace offers them.
    static func newWorkspace(project: String, state: String) -> NewWorkspaceMachines {
        let machines = NewWorkspaceMachines(
            project: project,
            places: [
                NewWorkspacePlace(
                    machine: thisMac,
                    path: "~/Projects/\(project)",
                    workspacesFolder: "~/.drakkar/worktrees/\(project)-1a2b3c4d",
                    branches: ["main", "feature/login"]
                ),
                NewWorkspacePlace(
                    machine: dev1,
                    path: "~/projects/\(project)",
                    workspacesFolder: "~/projects/\(project)/.worktrees",
                    setup: "uv sync",
                    mainNote: "a41c9e2, 1 behind origin/main",
                    branches: ["main"]
                ),
                NewWorkspacePlace(
                    machine: home,
                    path: "~/projects/\(project)",
                    workspacesFolder: "~/projects/\(project)/.worktrees"
                ),
            ],
            selected: state == "nw-machines-dev" || state == "nw-machines-only" ? dev1.name : nil,
            addable: ["dev-4"],
            originBranches: ["main", "feature/login"]
        ) { action in
            logger.info("new workspace action: \(String(describing: action))")
        }
        return machines
    }
}

/// A connection for Connect a server that does nothing: the harness sets the stage itself.
@MainActor
final class SampleConnector: ServerConnecting {
    func connect(to target: ConnectTarget) {}
    func trustHostKey() {}
    func answer(_ secret: String) {}
    func addKey(password: String) {}
    func useAnotherKey() {}
    func checkPublicKey() {}
    func cancel() {}
}

/// The actions of the sample machines, which the log keeps and nothing runs.
@MainActor
private final class LoggedMachineActions: MachineActing {
    static let shared = LoggedMachineActions()
    private static let logger = DrakkarLog(.app)

    func perform(_ action: MachineAction) {
        Self.logger.info("machine action: \(String(describing: action))")
    }
}

/// A setup's card before its setup came that stays up: the harness shows it as it is.
@MainActor
private final class QuietSetupOpening: MachineSetupOpeningDelegate {
    static let shared = QuietSetupOpening()

    func close(_ opening: MachineSetupOpening) {}
    func retry(_ opening: MachineSetupOpening) {}
}

/// A setup that does nothing: the harness moves the steps itself.
@MainActor
final class SampleSetting: MachineSetting {
    func fix(_ requirement: ServerRequirement.Kind, sudoPassword: String) {}
    func checkAgain() {}
    func install(_ agents: [AgentKind]) {}
    func prepareSignIn(of agent: AgentKind, _ method: AgentSignInMethod?) {}
    func signIn(_ agent: AgentKind, _ method: AgentSignInMethod, secret: String) {}
    func keepSync(of agent: AgentKind, instructions: Bool, connections: Bool) {}
    func checkAccess(_ hosting: String) {}
    func setIdentity(name: String, email: String) {}
    func addProject(_ name: String) {}
    func close() {}
}

/// The machines New workspace offers in a harness state (``MachinesHarnessFixture/newWorkspace(project:state:)``).
final class HarnessProjectPlaces: ProjectPlaces {
    private let state: String

    init(state: String) {
        self.state = state
    }

    func newWorkspaceMachines(for project: ProjectStore) -> NewWorkspaceMachines? {
        MachinesHarnessFixture.newWorkspace(project: project.project.name, state: state)
    }
}
#endif
