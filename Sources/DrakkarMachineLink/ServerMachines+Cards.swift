import DrakkarCore
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import DrakkarUI
import Foundation

extension ServerMachines {
    // MARK: - Connect a server

    /// Opens Connect a server with the hosts of the user's ssh config.
    func connectServer() {
        guard connecting == nil, setup == nil else { return }
        let connector = ServerConnector(
            makeSession: kit.makeSession,
            makeChecker: { [kit] session in kit.makeInstaller(session) },
            publicKey: kit.publicKey,
            pickKeyFile: kit.pickKeyFile
        )
        Task {
            let added = Set(store.servers.compactMap(\.configHost))
            let hosts = await kit.sshHosts().map { host in
                SSHHostChoice(
                    name: host.name,
                    address: host.address,
                    port: host.port,
                    jump: host.jump,
                    isAdded: added.contains(host.name)
                )
            }
            // Re-check after await: another card may have opened meanwhile.
            guard connecting == nil, setup == nil else { return }
            let card = ConnectServerModel(hosts: hosts, connector: connector, publicKey: kit.publicKeyPath)
            connector.model = card
            connector.onKeyFile = { [weak self] target, file in self?.keepKeyFile(file, of: target) }
            card.onConnected = { [weak self, weak connector] _ in
                guard let server = connector?.connected else { return }
                self?.closeConnect()
                self?.setUp(server)
            }
            card.onClose = { [weak self] in self?.closeConnect() }
            let shown = MachineCard.connectServer(card)
            connecting = ConnectCard(connector: connector, card: card, shown: shown)
            kit.show(shown)
        }
    }

    /// Closes the cards before the app quits; the ssh of a server not added yet goes with Connect's.
    package func closeCards() async {
        if let open = connecting {
            connecting = nil
            open.shown.close()
            await open.connector.close()
        }
        closeSetup(startingLink: false)
    }

    private func closeConnect() {
        connecting?.shown.close()
        connecting = nil
    }

    /// Use another key file… of a server already in the list: the machine keeps it; a new one keeps it from its
    /// setup on.
    private func keepKeyFile(_ file: String, of target: ConnectTarget) {
        let known = store.servers.first { server in
            target.configHost.map { $0 == server.configHost } ?? (server.address == target.address)
        }
        guard let known else { return }
        store.update(known.name) { $0.keyFile = file }
    }

    // MARK: - Setup

    /// Adds the server Connect a server reached and opens its setup.
    private func setUp(_ connected: ConnectedServer) {
        Task {
            await store.serversLoaded()
            guard setup == nil, let client = store.clientId else { return }
            var server = connected
            server.target.name = store.freeName(like: connected.target.name)
            let saved = SavedServer(
                name: server.target.name,
                address: server.target.address,
                port: server.target.port,
                configHost: server.target.configHost,
                keyFile: server.keyFile
            )
            let remote = remote(for: saved, session: server.session, client: client)
            store.add(saved, link: remote)
            refresh()
            await openSetup(server, remote: remote)
        }
    }

    /// Continue setup… and Sign in again… of a server in the list: the setup opens over its ssh, the server looked
    /// at anew; with `resumed`, at that step of the card, as the links of Settings › Machines open it.
    func continueSetup(_ name: String, resumed: SetupResume? = nil) {
        guard connecting == nil, setup == nil, let session = sessions[name], let remote = remotes[name],
            let saved = store.server(named: name)
        else {
            Self.log.notice("Setup of \(name, privacy: .private) did not open: another card is up or no link")
            return
        }
        Self.log.notice("Setup of \(name, privacy: .private): signing in to continue it")
        let target = ConnectTarget(
            name: saved.name,
            address: saved.address,
            port: saved.port,
            configHost: saved.configHost
        )
        Task {
            // ssh may ask a password or a code, and the sign-in or the look at the server may fail: Connect a server
            // comes up for either, with the question or the reason and Try again.
            guard let check = await signInAndCheck(name, over: session) else {
                Self.log.notice("Setup of \(name, privacy: .private) did not open: the user cancelled")
                // A sign-in the user gave up leaves the link to connect on its own.
                await remote.reconnectNow()
                return
            }
            Self.log.notice("Setup of \(name, privacy: .private): signed in and looked at, opening")
            let server = ConnectedServer(target: target, session: session, check: check, keyFile: saved.keyFile)
            await openSetup(server, remote: remote, resumed: resumed)
        }
    }

    /// Signs in to the server named `name` and looks at it, as Continue setup… asks: a question or a failure brings
    /// Connect a server up.
    ///
    /// - Returns: What the server has and lacks; `nil` when the user cancelled, or another sign-in of it runs.
    private func signInAndCheck(_ name: String, over session: any ServerSession) async -> ServerCheck? {
        guard signingIn[name] == nil, let saved = store.server(named: name) else { return nil }
        let target = ConnectTarget(
            name: saved.name,
            address: saved.address,
            port: saved.port,
            configHost: saved.configHost
        )
        let signing = ServerReconnector(target: target, session: session, show: kit.show)
        signingIn[name] = signing
        defer { if signingIn[name] === signing { signingIn[name] = nil } }
        let installer = kit.makeInstaller(session)
        return await signing.signInAndCheck { () async throws(HostInstallFailure) -> ServerCheck in
            try await installer.check()
        }
    }

    private func openSetup(_ server: ConnectedServer, remote: RemoteHostClient, resumed: SetupResume? = nil) async {
        let name = server.target.name
        let setter = ServerSetter(
            server: server,
            remote: remote,
            installer: kit.makeInstaller(server.session),
            build: kit.build,
            mac: await kit.mac()
        )
        // Re-check after await: a card may have opened, or the server gone.
        guard setup == nil, connecting == nil, remotes[name] === remote else {
            Self.log.notice("Setup of \(name, privacy: .private) did not open: another card is up or the server went")
            // A server added without its setup still gets its host: the link installs it when it finds none.
            if remotes[name] === remote { Task { await remote.start() } }
            return
        }
        setter.onSignedIn = { [weak self] method, date in
            self?.store.update(name) { saved in
                saved.signInMethod = method.rawValue
                saved.tokenSince = method == .token ? date : nil
            }
            self?.lookAtClaude(name)
        }
        setter.onSyncKept = { [weak self] instructions, connections in
            self?.store.update(name) { saved in
                saved.syncInstructions = instructions
                saved.syncConnections = connections
                saved.setupFinished = true
                saved.setupStep = nil
            }
            self?.lookAtClaude(name)
        }
        setter.onAddProject = { [weak self] project in
            // Add to takes over from the setup, which is done by then.
            self?.closeSetup()
            self?.onAddProject?(name, project)
        }
        setter.onNewWorkspace = { [weak self] in self?.closeSetup() }
        setter.onClaudeInstalled = { [weak self] in
            self?.lookAtClaudeVersion(name)
            self?.onClaudeInstalled?(name)
        }
        setter.onAccessChecked = { [weak self] hosting, access in self?.noteAccess(name, hosting, access) }
        setter.onIdentitySet = { [weak self] identity in self?.noteIdentity(name, identity) }
        let model = setter.makeModel()
        model.onClose = { [weak self] in self?.closeSetup() }
        model.offersCancel = store.server(named: name)?.setupFinished == false
        model.onCancelSetup = { [weak self] in self?.cancelSetup() }
        model.onOpenInTab = { [weak self] command in self?.onOpenInTab?(command) }
        model.onPickAnother = { [weak self] in self?.onShowWelcome?() }
        if let resumed {
            await setter.resume(at: resumed.step, fixing: resumed.fixing, checkingAccess: resumed.checkingAccess)
            // Re-check after await: a card may have opened, or the server gone.
            guard setup == nil, connecting == nil, remotes[name] === remote else { return }
        }
        let shown = MachineCard.setup(model)
        setup = SetupCard(name: name, setter: setter, model: model, shown: shown)
        kit.show(shown)
        // Set up… of a pane whose server lacks Claude Code: Install, as its button on Requirements would.
        if resumed?.installs == true { model.confirm() }
    }

    /// Closes the setup's card; its install, if under way, goes on.
    ///
    /// - Parameter startingLink: Whether the server's link starts, once its setup finished or Install ran: a setup
    ///   closed before Install puts nothing on the server, not even an update of a host left there before, until
    ///   Install or Continue setup… asks for it.
    func closeSetup(startingLink: Bool = true) {
        guard let open = setup else { return }
        setup = nil
        open.shown.close()
        // Where Continue setup… picks it up, and what Settings › Machines says it stopped at.
        let finished = store.server(named: open.name)?.setupFinished != false
        if !finished {
            store.update(open.name) { $0.setupStep = open.model.step.key }
            refresh()
        }
        let installed = !open.model.installItems.isEmpty
        if startingLink, finished || installed, let remote = remotes[open.name] { Task { await remote.start() } }
        // Its git step may have made the key or set the commits' name and email.
        lookAtGit(open.name)
    }

    /// Cancel setup: the server leaves the list as if never added, and what the setup put on it goes as Remove machine
    /// takes it.
    ///
    /// The install under way stops first. A server that got nothing of Drakkar leaves at once; else Remove machine asks
    /// in Settings › Machines, Stop drakkar-host and Delete ~/.drakkar-host ticked.
    private func cancelSetup() {
        guard let open = setup else { return }
        let name = open.name
        guard open.setter.stop() else {
            closeSetup()
            model.selected = name
            onShowMachines?()
            model.askToRemove(name, ticking: RemoveMachineChoice(stopHost: true, deleteHostFolder: true))
            return
        }
        // Not through closeSetup: its link would start, and put the host on the server.
        setup = nil
        open.shown.close()
        Self.log.notice("Setup of \(name, privacy: .private) cancelled before anything went on the server")
        Task { await remove(name, RemoveMachineChoice()) }
    }

    /// Reads the server's Claude sign-in again, after the setup changed it.
    private func lookAtClaude(_ name: String) {
        guard let remote = remotes[name] else { return }
        Task {
            let claude = try? await HostClaudeSetup(client: remote.client).authStatus()
            // Re-check after await: the server may have gone.
            guard remotes[name] === remote else { return }
            updateClaude(name, claude)
        }
    }
}
