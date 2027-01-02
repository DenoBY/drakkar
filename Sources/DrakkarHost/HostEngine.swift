import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The engine of a host: it serves its clients' connections and answers their calls, the same in the app
/// for this Mac as in `drakkar-host` on a server.
///
/// - A connection starts with `host.initialize`; any other call before it is refused with `unauthorized`.
/// - A method the engine does not know gets JSON-RPC `methodNotFound`, which a client reads as a host of
///   another build.
/// - Calls run side by side. A read listens to `$/cancel`; a change that carries a `requestKey` runs once
///   for all its repeats (``ChangeMemory``) and runs to its end.
/// - A result that can outgrow an RPC frame goes on a stream the answer names (`StreamedAnswer`).
/// - The machine it runs on comes in through `HostPlatform`; a daemon of its own, on a server, through
///   `HostDaemonControl`.
package actor HostEngine {
    /// Who the host is in the handshake.
    package struct Identity: Sendable, Hashable {
        package var hostId: HostID
        /// The build the host runs: a Mac's client asks for its own build exactly.
        package var build: String
        /// What Drakkar's MCP server names itself to the agents, the build unless given.
        package var version: String

        package init(hostId: HostID, build: String, version: String? = nil) {
            self.hostId = hostId
            self.build = build
            self.version = version ?? build
        }
    }

    package nonisolated let identity: Identity
    /// The engine's own background work, which ``stop()`` ends; a composition root adds what serves the engine alone.
    package nonisolated let background: TaskBag
    /// The stop under way, once ``stop()`` came: the engine takes no new connection or call.
    private var stopping: Task<Void, Never>?
    var isStopping: Bool { stopping != nil }
    /// The index of the agents' sessions, which the stop writes.
    private let sessionIndex: any SessionStore
    /// The run of this engine: it keeps no `requestKey` results from an earlier one.
    let runId: UUID
    /// The home folder of the engine's user, without a trailing slash.
    let homeFolder: String
    let platform: any HostPlatform
    /// The daemon the engine runs in, `nil` inside the app.
    let daemon: (any HostDaemonControl)?
    private let configuration: FrameConnection.Configuration
    private var clients: [ObjectIdentifier: Client] = [:]
    private let services: [String: any CallService]
    private let changes = ChangeMemory()
    private let deviceParams: DeviceParams
    /// The journal of events clients subscribe to with `events.subscribe`.
    private var journal: EventJournal
    package nonisolated let adapters: HostAgentAdapters
    /// The workspace of each agent pane, as the clients placed it.
    nonisolated let places: AgentPlaces
    /// The projects' preferences: which flow each follows among them.
    let preferences: PreferencesStore
    let flows: EngineFlows
    nonisolated let hooks: HookReading
    nonisolated let window: WindowAnswers
    /// The projects' lists of workspaces, which the engine follows for the clients that listed them.
    nonisolated let lists: WorkspaceLists
    nonisolated let editScopes: EditScopes
    nonisolated let groups: WorkspaceGroupStore
    /// The journal of notices for clients that were away (`notices.*`).
    let notices: NoticeBook
    /// Keeps the machine awake while its work goes on (`power.*`).
    let awake: AwakeKeeper
    let turns: EngineTurns
    let idleEnds: EngineIdleEnds
    let awayFromTabs: AwayFromTabs
    var pendingAsks: EnginePendingAsks { awayFromTabs.pendingAsks }
    var agentTerminals: EngineAgentTerminals { awayFromTabs.agentTerminals }
    var agentActions: EngineAgentActions { awayFromTabs.agentActions }
    var deviceDeletes: EngineDeviceDeletes { awayFromTabs.deviceDeletes }
    let pairedDevices: PairedDevices
    let work = EngineWork()
    /// Checks and runs the Deletes the machine's agents ask for of their own workspaces.
    let deleter: WorkspaceDeleter
    let removals: EngineRemovals
    let maker: DiskWorkspaceMaker
    let creations: WorkspaceCreations
    let runLog: WorkspaceRunFile
    let role: Role
    nonisolated let launches: AgentLaunches
    /// The families of the tools the engine answers for its agents (`HostEngine+Tools`).
    let tools: EngineTools
    nonisolated let machineConnections: MachineConnections
    nonisolated var connectionsBook: (any ConnectionsBook)? { machineConnections.book }
    nonisolated var connectionEdits: (any ConnectionsBookEdits)? { machineConnections.edits }
    /// The deletes, the staged values and what the clients were last told of the machine's connections.
    let connections: EngineConnections

    /// How long a daemon that gave way waits for its caller to hang up on the answer before it ends anyway.
    static let hangUpWait: Duration = .seconds(10)

    init(_ given: EngineGiven) {
        let (role, identity, platform, adapters) = (given.role, given.identity, given.platform, given.adapters)
        let (storage, seams) = (given.storage, given.seams)
        self.identity = identity
        background = given.background
        notices = NoticeBook(folder: storage.folder, log: platform.log)
        awake = AwakeKeeper(
            hold: platform.sleepHold,
            lid: platform.lid,
            power: platform.power,
            setting: given.keepAwake,
            releaseDelay: seams.awakeReleaseDelay
        )
        let runId = UUID()
        self.runId = runId
        homeFolder = PathKey.plain(given.home)
        journal = EventJournal(hostId: identity.hostId, runId: runId, capacity: Self.journalCapacity)
        self.platform = platform
        window = WindowAnswers(
            environments: ShellEnvironments(
                callers: HookCallerCheck(peers: platform.loopbackPeers),
                log: platform.log
            )
        )
        daemon = given.daemon
        configuration = given.configuration
        machineConnections = given.connections
        connections = EngineConnections(undoWindow: seams.connectionUndoWindow)
        self.role = role
        launches = AgentLaunches(
            adapters: adapters,
            files: AgentLaunchFileKeeper(log: platform.log),
            sessions: AutomationSessions(parts: given.automations.parts, adapters: adapters),
            firstFiles: platform.terminals.pastes?.first
        )
        self.adapters = adapters
        let turnTimings = seams.turnTimings
        let parts = EngineAssembly(given)
        let (folders, machine, serving) = (parts.folders, parts.machine, parts.serving)
        preferences = folders.preferences
        flows = EngineFlows(
            kept: folders.flows,
            builders: folders.flowPluginBuilders,
            fold: given.flowFold
        )
        places = folders.places
        creations = WorkspaceCreations(kept: folders.childStarts)
        lists = folders.lists
        groups = folders.groups
        editScopes = folders.scopes
        hooks = HookReading(
            adapters: adapters,
            places: folders.places,
            editScopes: folders.scopes,
            agentCopies: folders.agentCopies,
            alwaysWritable: adapters.all.flatMap(\.alwaysWritable) + EditScopeCheck.temporaryFolders,
            moveNotes: machine.moveNotes,
            log: platform.log,
            now: turnTimings.now
        )
        maker = machine.maker
        removals = EngineRemovals(
            retireWait: RetireWait(duration: given.retireWait, after: seams.deleteParts.afterRetireWait),
            mergeStops: machine.mergeStops
        )
        sessionIndex = machine.sessions
        turns = EngineTurns(
            adapters: adapters,
            places: folders.places,
            timings: turnTimings,
            serverProbe: platform.serverProbe,
            sessions: machine.sessions,
            liveSources: machine.liveSources,
            beats: machine.agentBeats
        )
        idleEnds = EngineIdleEnds(timings: turnTimings, role: role, records: launches.sessions)
        let askSources = PendingAskSources(adapters)
        awayFromTabs = AwayFromTabs(
            pendingAsks: EnginePendingAsks(askSources),
            setups: EngineSetups(projects: serving.projects),
            pushes: EnginePushes(given, projects: serving.projects, standing: notices.standing)
        )
        pairedDevices = parts.pairedDevices()
        runLog = machine.runLog
        tools = serving.tools
        deleter = serving.deleter
        deviceParams = serving.deviceParams
        services = parts.services()
        startFollowing(parts)
        EnginePendingAsks.follow(askSources, for: self)
    }

    deinit {
        // Its follow-ups hold the engine weakly but their streams for good: without the stop they never end.
        background.cancelFollowing()
    }

    /// Events the journal keeps for a client that comes back: one that missed more gets a snapshot.
    static let journalCapacity = 4096

    /// How long nothing has to work before the machine may sleep again: the gaps between an agent's turns.
    package static let awakeReleaseDelay = Duration.seconds(30)

    /// How many connections the engine serves: one ends when either side closes it.
    package var connectionCount: Int { clients.count }

    /// How many streams stay open after their answer, such as watches of folders, on every connection.
    var liveStreamCount: Int { clients.values.reduce(0) { $0 + $1.live.count } }

    package func accept(_ transport: any HostTransport, from peer: Peer) async {
        var configuration = configuration
        // The relay counts messages, and its own pings find a dead network.
        if peer.device != nil { configuration.pingInterval = .seconds(30) }
        await accept(transport, from: peer, configuration: configuration)
    }

    func disconnect(_ device: DeviceID) async {
        // All at once and first: a request already read, such as an Allow, would still run after the `await`.
        let gone = forget(device)
        await changes.forget(device)
        await close(gone)
    }

    func cut(_ device: DeviceID) {
        let gone = forget(device)
        background.run {
            await self.changes.forget(device)
            await self.close(gone)
        }
    }

    func cutWindows(provenBy owner: SigningPublicKey) {
        let gone = forget { $0 == .provenWindow(owner) }
        background.run { await self.close(gone) }
    }

    func keep(_ challenge: Challenge, for connection: FrameConnection) -> UUID? {
        let key = ObjectIdentifier(connection)
        clients[key]?.challenge = challenge
        return clients[key]?.number
    }

    func takeChallenge(of connection: FrameConnection) -> (number: UUID, challenge: Challenge)? {
        let key = ObjectIdentifier(connection)
        guard let client = clients[key], let challenge = client.challenge else { return nil }
        clients[key]?.challenge = nil
        return (client.number, challenge)
    }

    func windowProved(by owner: SigningPublicKey, on connection: FrameConnection) {
        clients[ObjectIdentifier(connection)]?.peer = .provenWindow(owner)
    }

    private func forget(_ device: DeviceID) -> [Client] {
        agentActions.forget(device)
        if isRemoved(device) { pushes.forget(device) }
        return forget { $0.device == device }
    }

    private func forget(_ isGone: (Peer) -> Bool) -> [Client] {
        let gone = clients.filter { isGone($0.value.peer) }.keys.compactMap { clients.removeValue(forKey: $0) }
        for client in gone {
            client.standing.end()
            for stream in client.live.values { stream.cancel() }
            agentTerminals.connectionGone(ObjectIdentifier(client.connection), on: self)
        }
        return gone
    }

    private func close(_ gone: [Client]) async {
        for client in gone {
            await client.connection.close()
            await left(client)
        }
    }

    var connectedDevices: Set<DeviceID> {
        Set(clients.values.filter(\.isIntroduced).compactMap(\.peer.device))
    }

    func pairedDevicesChanged(_ hasPairs: Bool) {
        pairedDevices.areThere = hasPairs
        pendingAsks.respondersChanged(on: self)
        awake.follow(hasDevice: hasPairs, on: self)
    }

    private func accept(
        _ transport: any HostTransport,
        from peer: Peer,
        configuration: FrameConnection.Configuration
    ) async {
        // A channel of a device removed this moment may still be on its way here.
        guard stopping == nil, !isRemoved(peer.device) else {
            await transport.close()
            return
        }
        let watched = peer.device.map { _ in DeviceTransport(transport) }
        var configuration = configuration
        configuration.rpcBacklog = min(configuration.rpcBacklog, peer.mostUnreadMessages)
        let connection = FrameConnection(
            transport: watched ?? transport,
            role: .host,
            configuration: configuration
        )
        let key = ObjectIdentifier(connection)
        clients[key] = Client(connection: connection, peer: peer)
        await connection.start()
        if let sentStreams = watched?.sentStreams {
            // swiftlint:disable:next unowned_task - the connection's own work
            Task { [weak self] in
                for await stream in sentStreams { await self?.wentOut(stream, to: key) }
            }
        }
        // The connection's own: they end with it, and the engine's stop closes it.
        // swiftlint:disable:next unowned_task - the connection's own work
        Task { [weak self] in
            for await stream in connection.laggingStreams {
                await self?.lagged(stream, from: key)
            }
        }
        // swiftlint:disable:next unowned_task - the connection's own work
        Task { [weak self] in
            for await message in connection.rpcMessages {
                await self?.received(Incoming.read(message), from: key)
            }
            await self?.ended(key)
        }
    }

    /// Opens a connection in memory, framed as over ssh: the app reaches this Mac's own host so.
    ///
    /// In memory the connection has no heartbeat: it cannot drop silently, and PINGs would only wake
    /// the Mac.
    ///
    /// - Returns: The client's end.
    package func connectInMemory(as peer: Peer = .window) async -> any HostTransport {
        let (client, host) = InMemoryTransport.pair()
        var configuration = configuration
        configuration.pingInterval = nil
        await accept(host, from: peer, configuration: configuration)
        return client
    }

    // MARK: - Calls

    private func received(_ incoming: Incoming, from key: ObjectIdentifier) async {
        guard let connection = clients[key]?.connection else { return }
        let envelope: RPCEnvelope
        switch incoming.envelope {
        case .success(let read): envelope = read
        case .failure(let error):
            send(RPCFailure(id: nil, error: error), on: connection)
            return
        }
        switch envelope {
        case .request(let id, let method):
            answer(id, method, incoming, from: key)
        case .notification(let method) where method == RPCNotificationMethod.cancel.name:
            guard let cancel = try? RPCCoding.decode(RPCNotification<CancelParams>.self, from: incoming.message) else {
                return
            }
            clients[key]?.running[cancel.params.id]?.cancel()
        case .notification:
            // A newer client's other notifications are additive.
            break
        case .success, .failure:
            // The host calls no client: a client that answers one disagrees with it about the protocol.
            platform.log.error("A client sent a response, but the host makes no calls; closing its connection.")
            await connection.close()
        }
    }

    private func answer(_ id: RequestID, _ method: String, _ incoming: Incoming, from key: ObjectIdentifier) {
        let message = incoming.message
        guard let client = clients[key] else { return }
        guard stopping == nil else {
            send(RPCFailure(id: id, error: RPCErrorObject(.refused(.stopping))), on: client.connection)
            return
        }
        if method == RPCMethod.initialize.name { return introduce(client, id, message, from: key) }
        guard client.isIntroduced, client.peer.mayCall(method) else {
            tellRefused(method, from: key)
            send(RPCFailure(id: id, error: RPCErrorObject(.unauthorized)), on: client.connection)
            return
        }
        switch method {
        case RPCMethod.handover.name:
            return handOver(id, message, of: client, from: key)
        case RPCMethod.shutdown.name:
            stop(id, message, on: client.connection) { (daemon, params: HostShutdownParams) async throws(HostError) in
                try await daemon.shutDown(endingSessions: params.endingSessions)
            }
            return
        default:
            break
        }
        if answersUploaded(id, method, incoming, from: key) { return }
        dispatch(id, method, incoming, of: client, from: key)
    }

    private func introduce(_ client: Client, _ id: RequestID, _ message: [UInt8], from key: ObjectIdentifier) {
        guard !client.isIntroduced || client.peer.device == nil else {
            send(RPCFailure(id: id, error: RPCErrorObject(.unauthorized)), on: client.connection)
            return
        }
        var client = client
        do {
            let params = try RPCCoding.decode(RPCRequest<InitializeParams>.self, from: message).params
            client.info = params.client
            client.origin = client.peer.origin(of: params.connection)
        } catch {
            send(RPCFailure(id: id, error: error), on: client.connection)
            return
        }
        client.isIntroduced = true
        clients[key] = client
        pendingAsks.respondersChanged(on: self)
        if let device = client.peer.device { pairedDevices.channelChanged(of: device, on: self) }
        reply(id, handshake(), on: client.connection)
    }

    /// Answers a call of a group the engine keeps itself, and runs the call of a service otherwise.
    private func dispatch(
        _ id: RequestID,
        _ method: String,
        _ incoming: Incoming,
        of client: Client,
        from key: ObjectIdentifier
    ) {
        if method == RPCMethod.agentReport.name {
            work.answerReport(id, incoming.message, on: client.connection, of: self)
            return
        }
        let answered = removals.answersDeleteWord(
            id,
            method,
            incoming.message,
            of: client.origin,
            connection: client.connection,
            on: self
        )
        if answered { return }
        switch method.prefix(while: { $0 != "." }) {
        case "events": answerEvents(id, method, incoming.message, from: key)
        case "notices": notices.answer(id, method, incoming.message, on: client.connection, of: self)
        case "power": awake.answer(id, method, incoming.message, on: client.connection, of: self)
        case "push":
            let caller = EnginePushes.Caller(id: id, peer: client.peer, connection: client.connection)
            pushes.answer(method, incoming.message, for: caller, on: self)
        case "flows": flows.answer(id, method, incoming.message, on: client.connection, of: self)
        case DeviceCall.group[...] where pairedDevices.takesCalls:
            let caller = PairedDevices.Caller(
                id: id,
                window: client.origin,
                peer: client.peer,
                connection: client.connection
            )
            pairedDevices.answer(method, incoming.message, for: caller, on: self)
        default: run(id, method, incoming, of: client, from: key)
        }
    }

    /// Runs a call of a service: a change once for all its repeats, a read until `$/cancel`.
    private func run(
        _ id: RequestID,
        _ method: String,
        _ incoming: Incoming,
        of client: Client,
        from key: ObjectIdentifier
    ) {
        guard let service = services[String(method.prefix { $0 != "." })] else {
            send(
                RPCFailure(id: id, error: RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)),
                on: client.connection
            )
            return
        }
        let requestKey: UUID?
        switch incoming.fields {
        case .success(let fields): requestKey = fields.requestKey
        case .failure(let error):
            send(RPCFailure(id: id, error: error), on: client.connection)
            return
        }
        guard beginsWork(id, from: key) else { return }
        tools.settings.noteScriptRun(method, incoming.message)
        let call = HostCall(
            method: method,
            message: incoming.message,
            connection: client.connection,
            origin: client.origin,
            peer: client.peer
        )
        let log = platform.log
        let (changes, deviceParams, standing) = (changes, deviceParams, client.standing)
        let work: @Sendable () async -> CallOutcome? = {
            await Self.run(call, on: service, checking: deviceParams, log: log) {
                await self.mayStart(call, standing)
            }
        }
        guard let requestKey, call.peer.keepsOutcome(of: method) else {
            clients[key]?.running[id] = Task {
                let outcome = await work()
                self.conclude(id, outcome, of: call, from: key)
            }
            return
        }
        // A change runs to its end, the engine's stop waits for it: a repeat of it on another connection may be waiting
        // for its outcome.
        background.run {
            let change = ChangeMemory.Key(requestKey, of: method, from: call.peer)
            let outcome = await changes.outcome(of: change, run: work)
            await self.conclude(id, outcome, of: call, from: key)
        }
    }

    // MARK: - What a client has under way

    private func beginsWork(_ id: RequestID, from key: ObjectIdentifier) -> Bool {
        guard let client = clients[key] else { return false }
        guard client.workCount < client.peer.mostWork else {
            send(RPCFailure(id: id, error: RPCErrorObject(.refused(.tooMuchAtOnce))), on: client.connection)
            return false
        }
        clients[key]?.callCount += 1
        return true
    }

    private func wentOut(_ stream: UInt32, to key: ObjectIdentifier) {
        clients[key]?.unread.taken(stream)
    }

    /// Delivers the outcome of `call` and tells the subscribers of what it changed.
    private func conclude(_ id: RequestID, _ outcome: CallOutcome?, of call: HostCall, from key: ObjectIdentifier) {
        deliver(outcome ?? .failure(RPCErrorObject(.unauthorized)), to: id, from: key)
        for notice in call.notices.posted {
            publish(.changed(notice.topic, kind: call.method, origin: notice.origin), key: notice.key)
        }
    }

    /// Answers a request whose params did not fit a frame once the whole of it came on the client's stream.
    ///
    /// - Returns: False for a request that came whole.
    private func answersUploaded(_ id: RequestID, _ method: String, _ incoming: Incoming, from key: ObjectIdentifier)
        -> Bool
    {
        guard case .success(let fields) = incoming.fields, let upload = fields.paramsUpload,
            let client = clients[key]
        else { return false }
        guard beginsWork(id, from: key) else { return true }
        // swiftlint:disable:next unowned_task - the call's own work
        Task {
            let call = HostCall(
                method: method,
                message: incoming.message,
                connection: client.connection,
                origin: "",
                peer: client.peer
            )
            var whole: Incoming?
            var refusal: HostError.RefusalReason?
            do {
                let bytes = try await call.upload(
                    upload,
                    atMost: client.peer.largestRequest,
                    patience: client.peer.uploadPatience
                )
                whole = await Incoming.read(bytes)
            } catch HostError.refused(let reason) {
                refusal = reason
            } catch {
                // The connection ended first: nobody is left to answer.
            }
            self.clients[key]?.callCount -= 1
            if let whole { self.answer(id, method, whole, from: key) }
            if let refusal {
                self.send(RPCFailure(id: id, error: RPCErrorObject(.refused(refusal))), on: client.connection)
            }
        }
        return true
    }

    private static func run(
        _ call: HostCall,
        on service: any CallService,
        checking deviceParams: DeviceParams,
        log: DrakkarLog,
        mayStart: @Sendable () async -> Bool
    ) async -> CallOutcome? {
        do {
            if call.peer.device != nil {
                guard await mayStart() else { return nil }
                try await deviceParams.check(call)
                guard await mayStart() else { return nil }
            }
            switch try await service.answer(call) {
            case .value(let value):
                return .value(value)
            case .streamed(let value):
                return .streamed(Array(try RPCCoding.encoder.encode(value)))
            case .live(let run):
                return .live(run)
            }
        } catch let error as HostError {
            return .failure(RPCErrorObject(error))
        } catch let error as RPCErrorObject {
            return .failure(error)
        } catch is CancellationError {
            return .failure(RPCErrorObject(.cancelled))
        } catch {
            log.error("\(call.method) failed: \(type(of: error))")
            return .failure(RPCErrorObject(.internal))
        }
    }

    private func deliver(_ outcome: CallOutcome, to id: RequestID, from key: ObjectIdentifier) {
        guard var client = clients[key] else { return }
        client.running[id] = nil
        client.callCount -= 1
        let connection = client.connection
        switch outcome {
        case .value(let value):
            clients[key] = client
            reply(id, value, on: connection)
        case .failure(let error):
            clients[key] = client
            send(RPCFailure(id: id, error: error), on: connection)
        case .streamed(let bytes):
            let device = client.peer.device
            let unread = clients.values.filter { $0.peer.device == device }.map(\.unread)
            guard device == nil || UnreadAnswers.mayAdd(bytes.count, to: unread) else {
                return deliver(.failure(RPCErrorObject(.refused(.tooMuchAtOnce))), to: id, from: key)
            }
            let stream = client.nextStream
            client.nextStream += 1
            if device != nil { client.unread.add(stream, size: bytes.count) }
            clients[key] = client
            reply(id, StreamedAnswer(streamId: stream), on: connection)
            // swiftlint:disable:next unowned_task - the call's own work
            Task {
                for chunk in StreamedAnswer.chunks(of: bytes, on: stream) {
                    // The connection ended: nobody is left to read the rest.
                    guard (try? await connection.write(chunk)) != nil else { return }
                }
            }
        case .live(let run):
            let stream = client.nextStream
            client.nextStream += 1
            let live = LiveStream(id: stream, connection: connection)
            client.liveStreams[stream] = live
            if client.peer.device != nil { client.unread.add(stream) }
            client.live[stream] = Task {
                await run(live)
                self.stopped(live, from: key)
            }
            clients[key] = client
            reply(id, StreamedAnswer(streamId: stream), on: connection)
        }
    }

    /// Tells a live stream that the connection dropped its queue, as it does a terminal's that fell behind.
    private func lagged(_ stream: UInt32, from key: ObjectIdentifier) {
        clients[key]?.liveStreams[stream]?.lag()
    }

    private func stopped(_ live: LiveStream, from key: ObjectIdentifier) {
        clients[key]?.live[live.id] = nil
        clients[key]?.liveStreams[live.id] = nil
        if !live.isFinished { wentOut(live.id, to: key) }
    }

    // MARK: - Events

    private func answerEvents(_ id: RequestID, _ method: String, _ message: [UInt8], from key: ObjectIdentifier) {
        guard var client = clients[key] else { return }
        do throws(RPCErrorObject) {
            switch method {
            case RPCMethod.eventsSubscribe.name:
                let params = try RPCCoding.decode(RPCRequest<EventsSubscribeParams>.self, from: message).params
                guard client.peer.mayFollow(params.topics) else { throw RPCErrorObject(.unauthorized) }
                client.topics.formUnion(params.topics)
                clients[key] = client
                if case .tail(let events) = journal.replay(since: params.since, topics: params.topics) {
                    let tail = EventsSubscribeResult(
                        hostId: identity.hostId,
                        head: journal.head,
                        snapshots: nil,
                        events: events.filter { client.peer.mayHear($0.body) }.map(client.peer.told),
                        runId: runId
                    )
                    // A tail longer than an RPC frame goes as the snapshots, as after a gap in the journal: the client
                    // then reads the topics' state anew.
                    if let json = try? RPCCoding.encode(RPCSuccess(id: id, result: tail)) {
                        try? client.connection.sendRPC(json)
                        return
                    }
                }
                let snapshots = params.topics.map { TopicSnapshot(topic: $0, payload: snapshot(of: $0)) }
                let result = EventsSubscribeResult(
                    hostId: identity.hostId,
                    head: journal.head,
                    snapshots: snapshots,
                    events: [],
                    runId: runId
                )
                reply(id, result, on: client.connection)
            case RPCMethod.eventsUnsubscribe.name:
                let params = try RPCCoding.decode(RPCRequest<EventsUnsubscribeParams>.self, from: message).params
                client.topics.subtract(params.topics)
                clients[key] = client
                reply(id, Empty(), on: client.connection)
            default:
                throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
            }
        } catch {
            send(RPCFailure(id: id, error: error), on: client.connection)
        }
    }

    /// The state of a topic for a client that missed its events: `null` for a topic without state of its own, which
    /// says only that the client knows nothing older.
    private func snapshot(of topic: EventTopic) -> JSONValue {
        switch topic {
        case .agents, .agentStarts, .pendingAsks, .terminals, .limits, .openTabs, .setups: agentsSnapshot(of: topic)
        case .notices: (try? JSONValue(encoding: notices.page(after: nil))) ?? .null
        case .machine: .object([AwakeStatus.eventKey: (try? JSONValue(encoding: awakeStatus)) ?? .null])
        case .flows: flows.snapshot
        case .connections: connections.callsSnapshot(on: self)
        case .connectionSignIns: connections.signInsSnapshot
        case .connectionBook: connections.bookSnapshot
        default: pairedDevices.snapshot(of: topic, on: self) ?? .null
        }
    }

    /// The connections of the clients subscribed to `topic` now that do what the engine asks of a window.
    func subscribers(of topic: EventTopic) -> Set<String> {
        Set(clients.values.filter { $0.topics.contains(topic) && $0.peer.appliesWindowActions }.map(\.origin))
    }

    var windowClient: String? {
        clients.values.first { $0.peer == .window && $0.topics.contains(.agentStarts) }?.origin
    }

    func appliesWindowActions(_ origin: String) -> Bool {
        clients.values.contains { $0.origin == origin && $0.peer.appliesWindowActions }
    }

    func nameGiven(at origin: String) -> String? {
        clients.values.first { $0.origin == origin }?.info.map { PlainLine($0.name).text }
    }

    /// A paired device counts while it is away too: its user is told by a notification.
    var hasResponder: Bool {
        pairedDevices.areThere || clients.values.contains { $0.isIntroduced && $0.peer.holdsAsks }
    }

    func isConnected(_ origin: String) -> Bool {
        clients.values.contains { $0.origin == origin }
    }

    func isOpen(_ connection: ObjectIdentifier) -> Bool { clients[connection] != nil }

    /// Adds an event to the journal and sends it to every client subscribed to its body's topic.
    func publish(_ body: HostEventBody, key: String) {
        let topic = body.topic
        // A project's preferences name the flow its plugin folder points at; their key is the project's root.
        if topic == .preferences { flows.preferencesChanged(ofProject: key, on: self) }
        if topic == .agents { turns.beats.told(of: key) }
        guard let event = try? journal.append(key: key, body: body, at: Timestamp(Date())),
            let told = ToldEvent(event, telling: body)
        else { return }
        for client in clients.values where client.topics.contains(topic) && client.peer.mayHear(body) {
            try? client.connection.sendRPC(told.json(for: client.peer))
        }
        pushes.take(body, key: key, on: self)
    }

    private func handshake() -> InitializeResult {
        InitializeResult(
            hostId: identity.hostId,
            build: identity.build,
            protocolVersion: ProtocolVersion.current,
            capabilities: Capability.ofHost,
            os: platform.system.os,
            arch: platform.system.arch,
            hostTime: Timestamp(Date()),
            runId: runId,
            home: homeFolder,
            shell: platform.shell,
            scratch: adapters.scratch?.path(percentEncoded: false)
        )
    }

    /// Answers `host.handover` or `host.shutdown`: the daemon lets go, the caller gets the answer, and the
    /// process ends once the caller hangs up on it, since the answer may still be queued until then.
    private func stop<Params: Codable & Sendable>(
        _ id: RequestID,
        _ message: [UInt8],
        on connection: FrameConnection,
        _ body: @escaping @Sendable (any HostDaemonControl, Params) async throws(HostError) -> Void
    ) {
        let params: Params
        do {
            params = try RPCCoding.decode(RPCRequest<Params>.self, from: message).params
        } catch {
            send(RPCFailure(id: id, error: error), on: connection)
            return
        }
        guard let daemon else {
            send(RPCFailure(id: id, error: RPCErrorObject(.refused(.notADaemon))), on: connection)
            return
        }
        // Not the engine's background work: the daemon's end, which it ends in, waits for the engine's stop.
        // swiftlint:disable:next unowned_task - the call's own work
        Task {
            do throws(HostError) {
                try await body(daemon, params)
            } catch {
                send(RPCFailure(id: id, error: RPCErrorObject(error)), on: connection)
                return
            }
            reply(id, Empty(), on: connection)
            await Self.waitForEnd(of: connection, upTo: Self.hangUpWait)
            await daemon.exit()
        }
    }

    private static func waitForEnd(of connection: FrameConnection, upTo limit: Duration) async {
        let (signal, continuation) = AsyncStream.makeStream(of: Void.self)
        let ended = Task {
            _ = await connection.ended()
            continuation.yield()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.yield()
        }
        for await _ in signal { break }
        ended.cancel()
        timer.cancel()
    }

    func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection) {
        do {
            try connection.sendRPC(try RPCCoding.encode(RPCSuccess(id: id, result: result)))
        } catch is HostError {
            platform.log.error("An answer did not fit an RPC frame or did not encode")
            send(RPCFailure(id: id, error: RPCErrorObject(.internal)), on: connection)
        } catch {
            // The connection ended: nobody is left to answer.
        }
    }

    /// Sends a failure; one that does not fit a frame or does not encode goes as `internal`, so the call
    /// never waits for ever.
    func send(_ failure: RPCFailure, on connection: FrameConnection) {
        let json: [UInt8]
        do {
            json = try RPCCoding.encode(failure)
        } catch {
            platform.log.error("A failure did not fit an RPC frame or did not encode")
            guard let plain = try? RPCCoding.encode(RPCFailure(id: failure.id, error: RPCErrorObject(.internal))) else {
                return
            }
            json = plain
        }
        try? connection.sendRPC(json)
    }

    // MARK: - Stop

    /// Stops the engine, as its daemon ends or the app quits, and returns once it stopped.
    ///
    /// It takes no new connection or call, ends its own background work, the workspaces' setups and teardowns and the
    /// servers its gateway keeps with their processes and its clients' connections, and keeps the session index; the
    /// machine's sessions, terminals and automation runs go on. A second call waits for the same stop.
    package func stop() async {
        if let stopping { return await stopping.value }
        let services = stopServices()
        let stop = Task { await services.stop() }
        stopping = stop
        await stop.value
    }

    private func stopServices() -> ServiceGroup {
        let (background, hookOrder, sessionIndex, scripts) = (background, hooks.order, sessionIndex, maker.scripts)
        let lists = lists
        let stop = ServiceGroup.Wait.ownWork
        let processStop = ServiceGroup.Wait.processes
        return ServiceGroup(
            [
                ServiceGroup.Entry("the engine's follow-ups", waits: stop) { await self.cancelFollowUps() },
                ServiceGroup.Entry("the hooks queued", waits: stop) { await hookOrder.enqueue {}.value(or: ()) },
                ServiceGroup.Entry("the workspaces' setups and teardowns", waits: processStop) {
                    await scripts.stopAll()
                },
                ServiceGroup.Entry("the connections' servers", waits: processStop) {
                    await self.connectionsBook?.gateway.stopAll()
                },
                ServiceGroup.Entry("the engine's work", waits: processStop) { await background.ended() },
                ServiceGroup.Entry("the session index", waits: .toEnd) { await sessionIndex.saveIndex() },
                ServiceGroup.Entry("the clients' connections", waits: processStop) { await self.closeClients() },
                ServiceGroup.Entry("the lists of workspaces", waits: stop) { await lists.stop() },
            ],
            log: platform.log
        )
    }

    private func cancelFollowUps() {
        background.cancelFollowing()
        agentActions.cancelAll()
    }

    /// Closes the clients' connections and waits for what ran on them, the live streams of language servers and
    /// questions among it.
    private func closeClients() async {
        let tasks = clients.values.flatMap { Array($0.running.values) + Array($0.live.values) }
        for client in clients.values { await client.connection.close() }
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    private func ended(_ key: ObjectIdentifier) async {
        guard let client = clients.removeValue(forKey: key) else { return }
        await left(client)
    }

    private func left(_ client: Client) async {
        agentTerminals.connectionGone(ObjectIdentifier(client.connection), on: self)
        openTabs.connectionGone(ObjectIdentifier(client.connection), on: self)
        setups.connectionGone(ObjectIdentifier(client.connection), on: self)
        pendingAsks.respondersChanged(on: self)
        if let device = client.peer.device { pairedDevices.channelChanged(of: device, on: self) }
        await lists.clientGone(client.origin)
        // Its dialogs are gone, and a Delete waits for its answer no more, once no other connection of it is left: the
        // end of one it replaced may come after the next one's handshake.
        if !isConnected(client.origin) {
            removals.deleteClientGone(client.origin)
            tools.settings.clientGone(client.origin, on: self)
            tools.applies.clientGone(client.origin, on: self)
            windowAsks.clientGone(client.origin)
            idleEnds.clientGone(client.origin, on: self)
            pairedDevices.windowGone(client.origin, on: self)
        }
        for task in client.running.values {
            task.cancel()
        }
        for task in client.live.values {
            task.cancel()
        }
        let end = await client.connection.ended()
        switch end {
        case .closed, .transportClosed:
            break
        case .timedOut, .violation, .creditViolation, .misdirectedInput, .overloaded:
            platform.log.error("A client connection broke: \(end)")
        }
    }
}

extension HostEngine {
    func isFollowed(_ topic: EventTopic) -> Bool {
        clients.values.contains { $0.topics.contains(topic) }
    }

    func isRemoved(_ device: DeviceID?) -> Bool { device.flatMap(pairedDevices.isPaired) == false }

    private func mayStart(_ call: HostCall, _ standing: Standing) -> Bool {
        !standing.isOver && !isRemoved(call.peer.device)
    }
}

extension HostEngine {
    private func handOver(_ id: RequestID, _ message: [UInt8], of client: Client, from key: ObjectIdentifier) {
        stop(id, message, on: client.connection) { (daemon, params: HandoverParams) async throws(HostError) in
            if case .stranger(let pid) = client.peer, await !daemon.isTakingOver(pid) {
                await self.tellRefused(RPCMethod.handover.name, from: key)
                throw .unauthorized
            }
            try await daemon.handOver(to: params.build)
        }
    }

    private func tellRefused(_ method: String, from key: ObjectIdentifier) {
        guard let client = clients[key], case .stranger(let pid) = client.peer, !client.isRefusalTold else { return }
        clients[key]?.isRefusalTold = true
        platform.log.error(
            "Refused process \(pid) on this machine: it is not one of Drakkar's.",
            detail: String(method.prefix(64))
        )
    }
}

private struct Client {
    let connection: FrameConnection
    var peer: HostEngine.Peer
    /// The engine's own: the `connection` of the handshake is the client's word.
    let number = UUID()
    var challenge: Challenge?
    /// Whether the client made the handshake, which every other call waits for.
    var isIntroduced = false
    var isRefusalTold = false
    /// Who the client said it is in the handshake.
    var info: ClientInfo?
    /// The connection the client named in the handshake: the origin of its changes.
    var origin = ""
    /// The id of the next stream the host sends; never used twice on a connection.
    var nextStream: UInt32 = 1
    /// Reads under way, which `$/cancel` stops.
    var running: [RequestID: Task<Void, Never>] = [:]
    var topics: Set<EventTopic> = []
    /// Streams that stay open after their answer, by id: they stop when the connection ends.
    var live: [UInt32: Task<Void, Never>] = [:]
    /// The same streams, which hear when the connection drops their queue.
    var liveStreams: [UInt32: LiveStream] = [:]
    let standing = Standing()
    /// A client may repeat an id, so ``running`` does not tell how many run.
    var callCount = 0
    var unread = UnreadAnswers()

    var workCount: Int { callCount + unread.count }
}

private final class Standing: Sendable {
    private let over = Atomic(false)

    var isOver: Bool { over.load(ordering: .acquiring) }

    func end() {
        over.store(true, ordering: .releasing)
    }
}

/// A message of a client as the engine reads it before it answers, read off the engine's actor: a large request
/// does not hold up the others.
private struct Incoming: Sendable {
    let message: [UInt8]
    let envelope: Result<RPCEnvelope, RPCErrorObject>
    /// The fields of a request the engine needs besides its params.
    let fields: Result<RequestFields, RPCErrorObject>

    @concurrent
    static func read(_ message: [UInt8]) async -> Incoming {
        let envelope = Result { () throws(RPCErrorObject) in try RPCEnvelope(json: message) }
        let fields: Result<RequestFields, RPCErrorObject> =
            if case .success(.request) = envelope {
                Result { () throws(RPCErrorObject) in try RPCCoding.decode(RequestFields.self, from: message) }
            } else {
                .success(RequestFields())
            }
        return Incoming(message: message, envelope: envelope, fields: fields)
    }
}

private struct RequestFields: Codable, Sendable {
    /// The stream a request too large for a frame comes on.
    var paramsUpload: UInt32?
    var requestKey: UUID?
}
