import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import DrakkarUI
import Foundation

/// Where the setup card of a server in the list opens: the setup at a step, or the card of one task.
enum SetupResume: Equatable {
    /// The setup with its steps at `step`, as Continue setup… opens it; with `installs`, the install starts at once,
    /// as Set up… of a pane whose server lacks Claude Code asks.
    case step(SetupStep, installs: Bool = false)
    /// The card of one task, as the links of the server's page open it.
    case card(SetupTask)

    /// The card the link of `action` opens: Show key and Set up git access… Git access, Change… of Commits as,
    /// Add a project…, Fix on server… of a missing sandbox, and the sign-in's Change…, Replace token…, Sign in again….
    static func card(of action: MachineAction) -> Self? {
        switch action {
        case .showKey: .card(.gitAccess)
        case .changeCommitIdentity: .card(.commits)
        case .addProject: .card(.addProject)
        case .fixSandbox: .card(.fix(.sandbox))
        case .signIn: .card(.signIn)
        default: nil
        }
    }

    /// The task of a card of one; `nil` for the setup.
    var task: SetupTask? {
        if case .card(let task) = self { task } else { nil }
    }
}

extension ServerMachines {
    /// Where Continue setup… opens the card of `name`: an unfinished setup's install from Requirements, where its button
    /// is, a later step where it stopped; a finished one where its card was closed, or at the first step it lacks of
    /// Git access and First project while that is not known.
    func resumeOfSetup(_ name: String) -> SetupResume? {
        guard let saved = store.server(named: name) else { return nil }
        let step = saved.setupStep.flatMap(SetupStep.init(key:))
        guard saved.setupFinished else { return step.flatMap { $0 > .install ? .step($0) : nil } }
        return .step(step ?? (gits[name]?.key == nil ? .git : .project))
    }

    /// Runs a link of a server's panel in Settings › Machines, its rename, Remove machine or Use this server.
    func performInPanel(_ action: MachineAction) {
        switch action {
        case .rename(let name, let typed):
            if let problem = rename(name, to: typed) {
                Self.log.notice("Rename of a server refused", detail: "\(name): \(problem)")
            }
        case .remove(let name, let choice):
            Task { await remove(name, choice) }
        case .restartHost(let name):
            restartHost(name)
        case .logs(let name):
            if onOpenLogs?(name) != true {
                Self.log.notice("Logs: the server does not answer", detail: name)
            }
        case .showKey(let name), .changeCommitIdentity(let name), .addProject(let name), .fixSandbox(let name):
            continueSetup(name, resumed: SetupResume.card(of: action))
        case .retrySync(let name):
            connectionsSync?.retry(name)
        default:
            performSheet(action)
        }
    }

    // MARK: - Use this server

    /// Runs what a sheet of Settings › Machines asks: Remove machine… and Use this server… open theirs, Use this server
    /// of its sheet takes the new install.
    func performSheet(_ action: MachineAction) {
        switch action {
        case .askToRemove(let name): model.askToRemove(name)
        case .askToUseServer(let name): model.askToUseServer(name)
        case .useServer(let name): useServer(name)
        default: break
        }
    }

    /// Use this server: the host that answered at the server's address is the server's from now on.
    ///
    /// The server keeps its name, how ssh reaches it and its Sync; Drakkar forgets the places of the old install and
    /// connects to the new one, and the setup opens again, as when the server was added: Claude Code, its sign-in and
    /// git access lived in the old install.
    func useServer(_ name: String) {
        guard case .needsAttention(.wrongHost(let another)) = statuses[name], let remote = remotes[name] else {
            Self.log.notice("Use this server: the server no longer reads as installed again", detail: name)
            return
        }
        // No id there yet: the first host to start there makes one, and the server keeps it once it answers.
        let host = another.id
        Task {
            guard await remote.takeHost(host) else {
                Self.log.notice("Use this server: another host answered meanwhile", detail: name)
                return
            }
            // Re-check after await: the server may have been removed or renamed meanwhile.
            guard let name = currentName(of: remote) else { return }
            Self.log.notice("Use this server: the server takes the new install", detail: name)
            forgetInstall(of: name)
            store.takeNewHost(host, for: name)
            refresh()
            await remote.reconnectNow()
            // Re-check after await: the server may have been removed or renamed meanwhile.
            guard let current = currentName(of: remote) else { return }
            continueSetup(current, resumed: resumeOfSetup(current))
        }
    }

    /// How long a host stopped from Remove machine has to come online first, when it is not.
    static let removeOnlineWait: Duration = .seconds(20)
    /// How long Restart host's command may take: it starts the new daemon and returns.
    static let restartLimit: Duration = .seconds(30)
    /// How long the removal of the host's folder may take: it waits up to 15 s for the stopped host's processes.
    static let removeFolderLimit: Duration = .seconds(60)

    // MARK: - Restart host

    /// Restart host: a fresh daemon of this build takes over from the running one by the daemons' handover, so the
    /// agents, shells and automation runs go on; the link reconnects to it by itself.
    ///
    /// The panel says `restarting…` from the click until the restart's command returns.
    func restartHost(_ name: String) {
        guard !restarting.contains(name), let session = sessions[name], let remote = remotes[name],
            statuses[name].map(Self.isOnline) == true, let command = try? RemoteCommand.hostRestart(build: kit.build)
        else { return }
        restarting.insert(name)
        refresh()
        Task {
            defer {
                // By its client, not the name: the server may have been renamed meanwhile.
                if let name = currentName(of: remote) { restarting.remove(name) }
                refresh()
            }
            do {
                let run = try await session.run(command, input: [], limit: Self.restartLimit)
                if run.status != 0 {
                    Self.log.error("Restart host of a server failed", detail: "\(name): \(run.errors)")
                }
            } catch {
                Self.log.error(
                    "Restart host of a server failed",
                    detail: "\(name): \(MachineWords.of(error))"
                )
            }
            // Re-check after await: the server may have been removed.
            guard currentName(of: remote) != nil else { return }
            await remote.reconnectNow()
        }
    }

    // MARK: - Remove

    /// Removes the server named `name` with what Remove machine ticked.
    ///
    /// Its host stops with its sessions and automation runs, then its folder goes, before it leaves the list. A host
    /// that does not stop keeps the server in the list, and its sheet says why; a folder that does not go is logged,
    /// and the server leaves the list all the same.
    func remove(_ name: String, _ choice: RemoveMachineChoice) async {
        if choice.stopHost, let remote = remotes[name], let session = sessions[name] {
            if let failure = await stopHost(name, remote: remote) {
                // Re-check after await: the server may have gone or been renamed meanwhile.
                if let name = currentName(of: remote) { model.stopFailed(name, failure) }
                return
            }
            if choice.deleteHostFolder {
                await deleteHostFolder(of: name, over: session)
            }
            // The link left its ssh signed in for the removal: it goes with the server.
            await session.close()
        }
        await forget(name)
        model.removed(name)
    }

    /// Stops the host of `name` with its sessions and automation runs, and hangs up at once.
    ///
    /// The daemon ends once its caller hangs up, and the link must not start it again through its proxy. The ssh stays
    /// signed in, for the removal of the folder: a new sign-in may ask what no card is up to answer.
    ///
    /// - Returns: Why the host did not stop; `nil` once it stopped.
    private func stopHost(_ name: String, remote: RemoteHostClient) async -> HostStopFailure? {
        let wait = Self.removeOnlineWait
        guard await isOnline(remote, within: wait) else {
            Self.log.error("Remove: the server did not come online; its host keeps running", detail: name)
            return .stayedOffline(seconds: Int(wait.components.seconds))
        }
        do {
            _ = try await remote.client.call(.shutdown, HostShutdownParams(endingSessions: true))
        } catch {
            Self.log.error("Remove: the host of a server did not stop", error: error, context: name)
            return Self.stopFailure(error)
        }
        await remote.stop(keepingLink: true)
        return nil
    }

    /// Why a shutdown call failed, as the Remove sheet says it.
    static func stopFailure(_ error: any Error) -> HostStopFailure {
        guard let error = error as? HostError else { return .refused(MachineWords.of(error)) }
        return error == .offline ? .dropped : .refused(error.words)
    }

    /// Waits for `remote` to be online, asking it to connect now when it is not.
    private func isOnline(_ remote: RemoteHostClient, within limit: Duration) async -> Bool {
        if case .online = await remote.status { return true }
        await remote.reconnectNow()
        let statuses = await remote.statuses()
        let watch = Task {
            for await status in statuses {
                if case .online = status { return true }
            }
            return false
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            watch.cancel()
        }
        defer { timer.cancel() }
        return await watch.value
    }

    /// Deletes Drakkar's files on the server named `name` over its ssh, once nothing of the stopped host runs: all of
    /// `~/.drakkar-host`, or only the server's part of it on a home other servers share.
    private func deleteHostFolder(of name: String, over session: any ServerSession) async {
        do {
            let command = try HostCommands.removeFolder(build: kit.build)
            let run = try await session.run(command, input: [], limit: Self.removeFolderLimit)
            let lines = run.output.split(whereSeparator: \.isNewline)
            if !lines.contains(where: { $0 == HostCommands.removedLine }) {
                let why =
                    if lines.contains(where: { $0 == HostCommands.busyLine }) {
                        "the host still runs"
                    } else if lines.contains(where: { $0 == HostCommands.sharedLine }) {
                        "the server's own key is not known, and the folder holds a part other servers may share"
                    } else {
                        run.errors
                    }
                Self.log.error("Remove: ~/.drakkar-host of a server stays", detail: "\(name): \(why)")
            }
        } catch {
            Self.log.error(
                "Remove: ~/.drakkar-host of a server stays",
                detail: "\(name): \(MachineWords.of(error))"
            )
        }
    }

    // MARK: - Git access and commits

    /// Reads the server's key and the commits' name and email again.
    func lookAtGit(_ name: String) {
        guard let remote = remotes[name] else { return }
        Task {
            let status: GitAccessStatus?
            do {
                status = try await HostGitAccess(client: remote.client).status()
            } catch {
                Self.log.error("Git access of a server not read", error: error, context: name)
                status = nil
            }
            // Re-check after await: the server may have gone, or been renamed.
            guard let name = currentName(of: remote) else { return }
            gits[name] = status
            refresh()
        }
    }

    /// Takes what a Check access found of a hosting from the server named `name`: a hosting it now reaches takes the
    /// projects there off `no access to origin`.
    func noteAccess(_ name: String, _ hosting: String, _ access: GitHosting.Access) {
        hostingAccess[name, default: [:]][hosting] = access
        if case .fetchAndPush = access { deniedOrigins[name]?.removeAll { GitHostings.host(of: $0) == hosting } }
        refresh()
    }

    /// Checks, quietly, whether the server's git reaches the origin of each project with a place there: one it is
    /// refused is `no access to origin` in its panel and yellow on its label until a Check access finds it reached.
    func checkPlacedOrigins(_ name: String, host: HostID) {
        guard let remote = remotes[name] else { return }
        Task {
            let origins = await kit.placedOrigins(host)
            let git = HostGitAccess(client: remote.client)
            var found: [(origin: String, access: GitRemoteAccess)] = []
            for origin in origins {
                guard let access = try? await git.status(checking: origin).remote else { continue }
                found.append((origin, access))
            }
            // Re-check after await: the server may have gone, or been renamed.
            guard let name = currentName(of: remote) else { return }
            for (origin, access) in found {
                if let hosting = GitHostings.host(of: origin) {
                    hostingAccess[name, default: [:]][hosting] = GitHostings.access(access)
                }
            }
            // Only a refusal: a hosting out of reach for a moment is not the key's fault.
            deniedOrigins[name] = found.compactMap { item in
                if case .denied = item.access { return item.origin }
                return nil
            }
            refresh()
        }
    }

    // MARK: - Claude Code

    /// Brings the server's Claude Code up to this Mac's version in the background, once a run for each version: the
    /// panel says `updating to …` meanwhile.
    func bringClaudeUp(_ name: String, to version: ClaudeVersion, remote: RemoteHostClient) {
        guard claudeUpdates[name] == nil, claudeUpdatesTried[name] != version else { return }
        claudeUpdatesTried[name] = version
        claudeUpdates[name] = version
        refresh()
        let lines = HostClaudeSetup(client: remote.client).install(version)
        Task {
            var failure: ClaudeSetupFailure?
            for await line in lines {
                if case .failed(let failed) = line { failure = failed }
            }
            // Re-check after await: the server may have gone, or been renamed.
            guard let name = currentName(of: remote) else { return }
            claudeUpdates[name] = nil
            if let failure {
                Self.log.error("Claude Code of a server not brought up", detail: MachineWords.of(failure))
            }
            refresh()
            lookAtClaudeVersion(name)
        }
    }

    /// Takes the commits' name and email the server named `name` has after the setup set them.
    func noteIdentity(_ name: String, _ identity: GitIdentity) {
        guard var status = gits[name] else {
            lookAtGit(name)
            return
        }
        status.identity = identity
        gits[name] = status
        refresh()
    }

    /// Puts what the server's git has into its panel: its key, or No key yet without; the hostings that refused it
    /// and the first origin of its places it does not reach, which the bell names; Commits as while it has a name and
    /// an email.
    func fillGit(of server: SavedServer, into detail: inout MachineDetail) {
        guard let status = gits[server.name] else { return }
        if status.key == nil {
            detail.git = .noKey
        } else {
            let refused = (hostingAccess[server.name] ?? [:]).compactMap { hosting, access -> String? in
                if case .denied = access { hosting } else { nil }
            }
            detail.git = GitFacts(
                refused: refused.sorted(),
                unreachableOrigin: deniedOrigins[server.name]?.first.map(PlaceAdder.shown(origin:))
            )
        }
        if let name = status.identity.name, let email = status.identity.email {
            detail.commits = "\(name) · \(email)"
        }
    }
}
