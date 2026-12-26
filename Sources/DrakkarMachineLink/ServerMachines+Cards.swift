import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import Foundation

extension ServerMachines {
    // MARK: - Connect a server

    /// Opens Connect a server with the hosts of the user's ssh config.
    func connectServer() {
        guard connecting == nil, setup == nil, opening == nil else { return }
        let connector = ServerConnector(
            makeSession: kit.makeSession,
            makeChecker: { [kit] session in kit.makeInstaller(session) },
            publicKey: kit.publicKey,
            pickKeyFile: kit.pickKeyFile,
            onKeyFile: { [weak self] target, file in self?.keepKeyFile(file, of: target) }
        )
        // Held for the work, while the card's actions hold them weakly.
        Task { [self, connector] in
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
            guard connecting == nil, setup == nil, opening == nil else { return }
            let card = ConnectServerModel(
                hosts: hosts,
                connector: connector,
                publicKey: kit.publicKeyPath,
                machineNames: store.servers.map(\.name) + [model.thisMac.name]
            ) { [weak self, weak connector] _ in
                guard let server = connector?.connected else { return }
                self?.closeConnect()
                self?.setUp(server)
            } closed: { [weak self] in
                self?.closeConnect()
            }
            connector.model = card
            connecting = ConnectCard(connector: connector, card: card, shown: kit.show(.connectServer(card)))
        }
    }

    /// Closes the cards before the app quits; the ssh of a server not added yet goes with Connect's.
    package func closeCards() async {
        if let open = connecting {
            connecting = nil
            open.shown.close()
            await open.connector.close()
        }
        if let opener = opening { closeOpening(opener) }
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
            guard setup == nil, opening == nil, let client = store.clientId else { return }
            var server = connected
            server.target.name = store.freeName(like: connected.target.name)
            let saved = SavedServer(
                name: server.target.name,
                address: server.target.address,
                port: server.target.port,
                configHost: server.target.configHost,
                keyFile: server.keyFile
            )
            takePrompts(of: server, savedAs: saved.name)
            let remote = remote(for: saved, session: server.session, client: client)
            store.add(saved, link: remote)
            refresh()
            let opener = showOpening(saved.name, subtitle: saved.address)
            await openSetup(server, remote: remote, opener: opener)
        }
    }

    /// Continue setup… and the links of a server's page: the setup opens over its ssh, the server looked at anew; with
    /// `resumed`, at that step, or the card of one task the link opens.
    ///
    /// The card comes up at the click, with a spinner until what it opens on came from the server, or why it did not.
    func continueSetup(_ name: String, resumed: SetupResume? = nil) {
        guard connecting == nil, setup == nil, opening == nil, signingIn[name] == nil, let session = sessions[name],
            let remote = remotes[name], let saved = store.server(named: name)
        else {
            Self.log.notice("Setup of a server did not open: another card is up or no link", detail: name)
            return
        }
        Self.log.notice("Setup of a server: signing in to continue it", detail: name)
        let target = ConnectTarget(
            name: saved.name,
            address: saved.address,
            port: saved.port,
            configHost: saved.configHost
        )
        let opener = showOpening(name, subtitle: saved.address, task: resumed?.task)
        Task {
            // Closed before the sign-in began: nothing to stop.
            guard opening === opener else { return }
            // ssh may ask a password or a code: the question comes up over the card.
            guard let check = await signInAndCheck(name, over: session, opener: opener) else {
                Self.log.notice("Setup of a server did not open: the user cancelled", detail: name)
                closeOpening(opener)
                // A sign-in the user gave up leaves the link to connect on its own.
                await remote.reconnectNow()
                return
            }
            Self.log.notice("Setup of a server: signed in and looked at, opening", detail: name)
            let server = ConnectedServer(target: target, session: session, check: check, keyFile: saved.keyFile)
            await openSetup(server, remote: remote, resumed: resumed, opener: opener)
        }
    }

    /// Shows the setup's card, or the card of `task`, at once, a spinner in it until its setup comes.
    private func showOpening(_ name: String, subtitle: String, task: SetupTask? = nil) -> SetupOpener {
        // The first setup offers this Mac's agents; a server set up shows its own.
        let agents = store.server(named: name).flatMap { $0.setupFinished ? $0.agents : nil } ?? macAgents
        let card = MachineSetupOpening(
            machine: name,
            subtitle: subtitle,
            task: task,
            agents: agents.isEmpty ? [.impliedAgent] : agents,
            delegate: self
        )
        let opener = SetupOpener(name: name, card: card, shown: kit.show(.setup(card)))
        opening = opener
        return opener
    }

    /// Takes the card down before its setup came: the sign-in it waits for stops.
    func closeOpening(_ opener: SetupOpener) {
        guard opening === opener else { return }
        opening = nil
        opener.shown.close()
        opener.answered(false)
        opener.signing?.cancel()
    }

    /// Signs in to the server named `name` and looks at it, as Continue setup… asks: a question brings Connect a server
    /// up, a failure shows in the card of `opener`.
    ///
    /// - Returns: What the server has and lacks; `nil` when the user cancelled, or another sign-in of it runs.
    private func signInAndCheck(
        _ name: String,
        over session: any ServerSession,
        opener: SetupOpener
    ) async -> ServerCheck? {
        guard signingIn[name] == nil, let saved = store.server(named: name) else { return nil }
        let target = ConnectTarget(
            name: saved.name,
            address: saved.address,
            port: saved.port,
            configHost: saved.configHost
        )
        let signing = ServerReconnector(target: target, session: session, show: kit.show) { [weak opener] reason in
            await opener?.failed(reason) ?? false
        }
        signingIn[name] = signing
        opener.signing = signing
        // By the sign-in, not the name: the server may have been renamed meanwhile.
        defer { signingIn = signingIn.filter { $0.value !== signing } }
        let installer = kit.makeInstaller(session)
        return await signing.signInAndCheck { () async throws(HostInstallFailure) -> ServerCheck in
            try await installer.check()
        }
    }

    /// Puts the setup into the card of `opener` once what it opens on came; the card stays up meanwhile.
    private func openSetup(
        _ server: ConnectedServer,
        remote: RemoteHostClient,
        resumed: SetupResume? = nil,
        opener: SetupOpener
    ) async {
        var name = server.target.name
        let setter: ServerSetter
        if let goingOn = installsGoingOn[ObjectIdentifier(remote)], goingOn.isInstalling {
            goingOn.server = server
            setter = goingOn
        } else {
            setter = ServerSetter(
                server: server,
                remote: remote,
                installer: kit.makeInstaller(server.session),
                build: kit.build,
                mac: await kit.mac(),
                delegate: self
            )
        }
        // Re-check after await: the card may have been closed, or the server gone or renamed.
        guard isOpen(opener, of: name, remote: remote), let current = currentName(of: remote) else { return }
        name = current
        let saved = store.server(named: name)
        // A setup from its first step offers all this Mac's agents; one taken up again, those the server was given.
        var chosen = resumed == nil ? nil : saved?.agents
        if case .step(_, _, let agent?)? = resumed {
            chosen = AgentKind.agents.filter { $0 == agent || saved?[$0] != nil }
        }
        let model = setter.makeModel(chosen: chosen)
        if let saved, saved.setupFinished { Self.keepConsents(of: saved, in: model) }
        for (hosting, access) in git.accessChecked(of: name) { model.accessChecked(hosting, access) }
        model.projectsThere = Set((projects[name] ?? []).map(\.name))
        model.delegate = self
        model.offersCancel = store.server(named: name)?.setupFinished == false
        model.proxy = agentProxy.map {
            SetupProxy(source: $0, server: name, agents: model.agents, isNew: resumed == nil)
        }
        if let resumed {
            switch resumed {
            case .step(let step, _, _): await setter.resume(at: step)
            case .card(let task): await setter.openCard(task)
            }
            // Re-check after await: the card may have been closed, or the server gone or renamed.
            guard isOpen(opener, of: name, remote: remote), let current = currentName(of: remote) else { return }
            name = current
        }
        opening = nil
        installsGoingOn[ObjectIdentifier(remote)] = nil
        setup = SetupCard(name: name, setter: setter, model: model, shown: opener.shown)
        opener.card.loaded(model)
        // Set up… of a pane whose server lacks the agent, and Install… of the server's page: as the button of
        // Requirements would.
        if case .step(.requirements, installs: true, _)? = resumed { model.confirm() }
    }

    /// The setup of a server set up before begins with what the user agreed to sync there: connections carry secrets.
    private static func keepConsents(of server: SavedServer, in model: MachineSetupModel) {
        model.syncConnections = server.syncConnections
        for agent in server.agents {
            model.signIn(of: agent)?.syncsInstructions = server[agent]?.syncsInstructions ?? true
        }
    }

    /// Whether the card of `opener` still waits for its setup, its server still there; it goes when not.
    private func isOpen(_ opener: SetupOpener, of name: String, remote: RemoteHostClient) -> Bool {
        let closed = opening !== opener
        let current = currentName(of: remote)
        guard closed || current == nil || setup != nil || connecting != nil else { return true }
        Self.log.notice("Setup of a server did not open: its card was closed or the server went", detail: name)
        closeOpening(opener)
        // Closed before its setup came, as Close of the setup: a server set up before keeps its link going, one not
        // set up waits for Continue setup….
        if let current, store.server(named: current)?.setupFinished != false { Task { await remote.start() } }
        return false
    }

    /// Closes the setup's card; its install, if under way, goes on, and a sign-in waiting for its code stops.
    ///
    /// - Parameters:
    ///   - startingLink: Whether the server's link starts, once its setup finished or Install ran: a setup closed
    ///     before Install puts nothing on the server, not even an update of a host left there before, until Install or
    ///     Continue setup… asks for it.
    ///   - atItsEnd: Whether the user ended the setup on its last step another way than from Done, as Add <project>…
    ///     does; a card of one task ends no setup.
    func closeSetup(startingLink: Bool = true, atItsEnd: Bool = false) {
        guard let open = setup else { return }
        setup = nil
        open.shown.close()
        open.setter.close()
        installsGoingOn = installsGoingOn.filter { $0.value.isInstalling }
        if open.setter.isInstalling, let remote = remotes[open.name] {
            installsGoingOn[ObjectIdentifier(remote)] = open.setter
        }
        let finished = store.server(named: open.name)?.setupFinished != false
        let saved = store.server(named: open.name)
        // A card of one task leaves the setup where it was: its strip and Continue setup… stay as they were.
        let isSetup = open.model.task == nil
        if isSetup, atItsEnd || open.model.step == .done {
            // Gone through to its end, the card left its optional steps undone by the user's choice: the panel stops
            // asking for them.
            if saved?.setupCardDone != true || saved?.setupStep != nil {
                store.update(open.name) { saved in
                    saved.setupCardDone = true
                    saved.setupStep = nil
                }
                refresh()
            }
        } else if isSetup, !finished || saved?.setupCardDone != true {
            // Where Continue setup… picks it up, and what Settings › Machines says an unfinished setup stopped at.
            store.update(open.name) { $0.setupStep = open.model.step.key }
            refresh()
        }
        let installed = !open.model.installItems.isEmpty
        if startingLink, finished || installed, let remote = remotes[open.name] { Task { await remote.start() } }
        // Its git step may have made the key or set the commits' name and email. Commits as tells what the server's
        // git took once it took it: a look now may read the old name and come back after.
        if open.model.task != .commits { lookAtGit(open.name) }
        // Requirements and Fix on may have installed what the sandbox lacked: the host told it only on coming online.
        lookAtCheck(open.name)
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
            windows?.showMachines()
            model.askToRemove(name, ticking: RemoveMachineChoice(stopHost: true, deleteHostFolder: true))
            return
        }
        // Not through closeSetup: its link would start, and put the host on the server.
        setup = nil
        open.shown.close()
        Self.log.notice("Setup of a server cancelled before anything went on the server", detail: name)
        Task { await remove(name, RemoveMachineChoice()) }
    }

    /// Reads the server's check again, after the setup or Fix on may have changed what it has.
    private func lookAtCheck(_ name: String) {
        guard let remote = remotes[name] else { return }
        Task {
            let check = try? await remote.client.call(.hostCheck, Empty())
            // Re-check after await: the server may have gone, or been renamed.
            guard let check, let name = currentName(of: remote) else { return }
            updateCheck(name, check)
        }
    }

    private func lookAtSignIns(_ name: String) {
        guard let remote = remotes[name], let agents = store.server(named: name)?.agents else { return }
        Task {
            guard let signIns = try? await Self.signIns(of: agents, through: remote.client) else { return }
            // Re-check after await: the server may have gone, or been renamed.
            guard let name = currentName(of: remote) else { return }
            updateSignIns(name, signIns)
        }
    }
}

/// Takes what the setup tells of the server by its client, not its name: it may be renamed while the card is up.
extension ServerMachines: ServerSetterDelegate {
    package func currentName(of setter: ServerSetter) -> String? {
        currentName(of: setter.remote)
    }

    package func setter(_ setter: ServerSetter, puts agents: [AgentKind]) {
        guard let name = currentName(of: setter.remote) else { return }
        store.update(name) { saved in
            for agent in agents where saved[agent] == nil { saved[agent] = SavedServerAgent() }
            // Only a server still being set up drops an agent: later it has the agent already.
            guard !saved.setupFinished else { return }
            for agent in saved.agents where !agents.contains(agent) { saved[agent] = nil }
        }
    }

    package func setter(_ setter: ServerSetter, signedIn agent: AgentKind, _ method: AgentSignInMethod, at date: Date) {
        guard let name = currentName(of: setter.remote) else { return }
        store.update(name) { saved in
            var kept = saved[agent] ?? SavedServerAgent()
            kept.signInMethod = method
            kept.tokenSince = method == .token ? date : nil
            saved[agent] = kept
        }
        signedIn(name, agent)
        lookAtSignIns(name)
    }

    package func setter(_ setter: ServerSetter, found method: AgentSignInMethod, signInOf agent: AgentKind) {
        guard let name = currentName(of: setter.remote), let saved = store.server(named: name),
            saved.agents.contains(agent), saved[agent]?.signInMethod == nil
        else { return }
        store.update(name) { $0[agent]?.signInMethod = method }
        lookAtSignIns(name)
    }

    package func setter(
        _ setter: ServerSetter,
        keptSyncOf agent: AgentKind,
        instructions: Bool,
        connections: Bool
    ) {
        guard let name = currentName(of: setter.remote) else { return }
        store.update(name) { saved in
            saved[agent]?.syncsInstructions = instructions
            saved.syncConnections = connections
            saved.setupFinished = true
            saved.setupStep = nil
        }
        lookAtSignIns(name)
    }

    package func setter(_ setter: ServerSetter, addsProject project: String) {
        guard let name = currentName(of: setter.remote) else { return }
        // Add to takes over from the card: the setup is done by then, Add a project to has done its part.
        closeSetup(atItsEnd: true)
        places?.addTo(offered: project, on: name)
    }

    package func agentInstalled(by setter: ServerSetter) {
        guard let name = currentName(of: setter.remote) else { return }
        lookAtAgentVersions(name)
        places?.agentInstalled(on: name)
    }

    package func setter(_ setter: ServerSetter, checked access: GitHosting.Access, of hosting: String) {
        guard let name = currentName(of: setter.remote) else { return }
        noteAccess(name, hosting, access)
    }

    package func setter(_ setter: ServerSetter, setIdentity identity: GitIdentity) {
        guard let name = currentName(of: setter.remote) else { return }
        noteIdentity(name, identity)
    }
}

extension ServerMachines: MachineSetupOpeningDelegate, MachineSetupDelegate {
    package func close(_ opening: MachineSetupOpening) {
        guard let opener = self.opening, opener.card === opening else { return }
        closeOpening(opener)
    }

    package func retry(_ opening: MachineSetupOpening) {
        guard let opener = self.opening, opener.card === opening else { return }
        opener.answered(true)
    }

    package func setupClosed(_ setup: MachineSetupModel) {
        closeSetup()
    }

    package func setupCancelled(_ setup: MachineSetupModel) {
        cancelSetup()
    }

    package func setup(_ setup: MachineSetupModel, opensInTab command: String) {
        windows?.openInTab(command)
    }

    package func setupPicksAnotherProject(_ setup: MachineSetupModel) {
        windows?.showWelcome()
    }
}
