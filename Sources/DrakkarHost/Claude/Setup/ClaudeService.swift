import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `claude.*` group: the Claude Code a server's host installs, sets up and signs in for its agents.
struct ClaudeService: CallService {
    let setup: ClaudeSetup
    let watches: Watches

    var group: String { "claude" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(ClaudeCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        do throws(ClaudeSetupFailure) {
            return try await answer(request)
        } catch {
            throw HostError.claude(error)
        }
    }

    private func answer(_ request: ClaudeCall) async throws(ClaudeSetupFailure) -> CallReply {
        switch request {
        case .status:
            return .value(ClaudeSetupStatus(installed: setup.installer.installed()))
        case .install(let version, let id):
            let lines = await setup.installer.install(version)
            return await live(id) { stream in await Self.forward(lines, to: stream) }
        case .instructionsList:
            return .value(ClaudeInstructionsList(files: await setup.sync.instructions()))
        case .instructionsSync(let files):
            return .value(try await setup.sync.syncInstructions(files))
        case .settingsSync(let settings):
            return .value(try await setup.sync.syncSettings(settings))
        case .authStatus:
            return .value(try await setup.auth.status())
        case .authLogin(let id):
            let lines = await setup.auth.login(id)
            return await live(id) { stream in await Self.forward(lines, to: stream) }
        case .proxySet(let proxy):
            try await setup.setProxy(proxy)
            return .value(Empty())
        case .proxyCheck:
            return .value(await setup.checkProxy())
        case .authSubmitCode, .authSetToken, .authLogout, .stop:
            try await act(request)
            return .value(Empty())
        }
    }

    /// Does what a call that answers nothing asks.
    private func act(_ request: ClaudeCall) async throws(ClaudeSetupFailure) {
        switch request {
        case .authSubmitCode(let id, let code): try await setup.auth.submit(code, to: id)
        case .authSetToken(let kind, let value): try await setup.auth.setToken(kind, value)
        case .authLogout: try await setup.auth.logout()
        case .stop(let id): await watches.stop(id)
        default: break
        }
    }

    /// A live stream that `work` writes until `claude.stop` with `id` or the end of the connection.
    private func live(_ id: UUID, _ work: @escaping @Sendable (LiveStream) async -> Void) async -> CallReply {
        await watches.expect(id)
        let watches = watches
        return .live { stream in
            let task = Task { await work(stream) }
            guard await watches.add(id, task) else {
                task.cancel()
                await task.value
                return
            }
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            await watches.remove(id, task)
        }
    }

    /// Sends every line of `lines`, a JSON value a line, then ends the stream.
    private static func forward<Line: Encodable & Sendable>(_ lines: AsyncStream<Line>, to stream: LiveStream) async {
        let encoder = RPCCoding.encoder
        for await line in lines {
            guard let encoded = try? encoder.encode(line) else { break }
            do {
                try await stream.write(Array(encoded) + [UInt8(ascii: "\n")])
            } catch {
                break
            }
        }
        stream.finish()
    }
}

/// What a server's host keeps of Claude Code for its agents: its versions, the user's instructions and settings,
/// and the sign-in.
package struct ClaudeSetup: Sendable {
    package let folders: ClaudeSetupFolders
    package let installer: ClaudeInstaller
    package let sync: ClaudeConfigSync
    package let auth: ClaudeAuth
    /// The proxy the client gave the agents.
    package let proxyKeeper: ClaudeProxy
    private let hostEnvironment: [String: String]
    private let processes: any ProcessRunner

    /// The host's Claude Code in `folders`, on `platform`.
    ///
    /// - Parameters:
    ///   - folders: Where it keeps everything.
    ///   - platform: The machine.
    ///   - hostEnvironment: The host's own environment, for its proxy when the client gave none, and its language.
    package init(folders: ClaudeSetupFolders, platform: any HostPlatform, hostEnvironment: [String: String]) {
        self.folders = folders
        let keeper = ClaudeProxy(folders: folders)
        let proxy: @Sendable () -> [String: String] = {
            HostClaudeEnvironment.proxy(given: keeper.kept(), host: hostEnvironment)
        }
        installer = ClaudeInstaller(folders: folders, platform: platform, proxy: proxy)
        sync = ClaudeConfigSync(folders: folders)
        proxyKeeper = keeper
        processes = platform.processes
        self.hostEnvironment = hostEnvironment
        let language = hostEnvironment["LANG"]
        auth = ClaudeAuth(folders: folders, installer: installer, runner: platform.processes) {
            HostClaudeEnvironment.variables(folders: folders, proxy: proxy(), signIn: nil, language: language)
        }
    }

    /// The proxy Drakkar's own programs reach the network by, the downloads of Claude Code and its sign-in among them:
    /// the one the client gave, else the host's own.
    package func proxy() -> [String: String] {
        HostClaudeEnvironment.proxy(given: proxyKeeper.kept(), host: hostEnvironment)
    }

    /// The variables the agents' settings files carry over the project's and the user's: the proxy the client gave,
    /// else the host's own `NO_PROXY` with loopback.
    ///
    /// Settings of the command line win over a project's `.claude/settings.json`, whose `env` would beat an
    /// environment; `NO_PROXY` there keeps the hooks on loopback, also from a proxy such a file sets.
    package func agentSettingsEnvironment() -> [String: String] {
        if let given = proxyKeeper.kept()?.variables, !given.isEmpty { return given }
        return NoProxy.keepingLoopback(settings: [:], environment: hostEnvironment)
    }

    /// Keeps `proxy` for the agents and the downloads, `nil` forgetting it, and takes out of the agents'
    /// `settings.json` the proxy variables an older Drakkar carried there.
    ///
    /// - Throws: `ClaudeSetupFailure.diskFailed` when either file cannot be written.
    package func setProxy(_ proxy: AgentProxy?) async throws(ClaudeSetupFailure) {
        try proxyKeeper.keep(proxy)
        try await sync.dropProxyVariables()
    }

    /// Asks the Anthropic API through the proxy the agents get, as they would.
    package func checkProxy() async -> AgentProxyCheck {
        await ClaudeProxy.check(proxyKeeper.kept(), variables: proxy(), runner: processes)
    }

    /// The environment of an agent the host starts: the sign-in's variable included; the proxy the client gave is in
    /// its settings file instead (``agentSettingsEnvironment()``).
    package func agentEnvironment() -> [String: String] {
        let language = hostEnvironment["LANG"]
        return HostClaudeEnvironment.variables(
            folders: folders,
            proxy: HostClaudeEnvironment.agentProxy(given: proxyKeeper.kept(), host: hostEnvironment),
            signIn: auth.signInVariable(),
            language: language
        )
    }
}

extension ClaudeSetup: HostAgentSetup {
    package var scratch: URL { folders.scratch }

    package func program() -> URL? {
        installer.current()
    }

    package func keepCurrent(every interval: Duration) async {
        await installer.keepCurrent(every: interval)
    }

    package func headlessRunner(processes: any ProcessRunner) -> any AgentHeadlessRunning & AgentAskRunning {
        let installer = installer
        let keeper = proxyKeeper
        return ClaudeHeadlessRunner(
            runner: processes,
            proxy: { keeper.kept() },
            sessionFolders: folders.claudeFolders,
            locate: { _ in installer.current().map(AgentLocation.found) ?? .notFound(configuredPath: nil) }
        )
    }

    package func liesByWorkspaceID(session: String, workspace id: UUID) -> Bool {
        let byID = folders.claudeFolders.projects.appending(
            path: ProjectFolderName.workspace(id),
            directoryHint: .isDirectory
        )
        return FileManager.default.fileExists(
            atPath: byID.appending(path: session + ".jsonl").path(percentEncoded: false)
        )
    }

    package func service() -> AgentSetupService {
        AgentSetupService(calls: ClaudeService(setup: self, watches: Watches()))
    }
}
