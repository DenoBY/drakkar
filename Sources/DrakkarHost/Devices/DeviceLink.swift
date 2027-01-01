import DrakkarLink
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

actor DeviceLink {
    private let pair: DevicePair
    private let source: any DevicePairSource
    private let line: RelayLine
    private let address: String
    private let build: String?
    private let log: DrakkarLog
    private let engine: EngineReach<any DevicesEngine>
    private var servers: [SigningPublicKey]
    private var knownServers: [SigningPublicKey]?
    private var sentServers: [[SigningPublicKey]] = []
    private var ask: (@Sendable (RelayRequest) async -> Void)?
    private var isSaidToBeClosed = false
    private var isListStrange = false

    init(
        pair: DevicePair,
        source: any DevicePairSource,
        line: RelayLine,
        address: String,
        build: String?,
        log: DrakkarLog,
        engine: EngineReach<any DevicesEngine>
    ) {
        self.pair = pair
        self.source = source
        self.line = line
        self.address = address
        self.build = build
        self.log = log
        self.engine = engine
        servers = pair.servers
    }

    func run() async {
        await line.run { await self.use($0) }
    }

    func letIn(_ servers: [SigningPublicKey]) async {
        guard servers != self.servers else { return }
        self.servers = servers
        if let ask { await sendServers(ask) }
    }

    func namedAgain() async {
        await line.namedAgain()
    }

    private func sendServers(_ ask: @Sendable (RelayRequest) async -> Void) async {
        sentServers.append(servers)
        await ask(.servers(servers))
    }

    private func use(_ socket: any RelaySocket) async -> RelayEnd {
        (isSaidToBeClosed, isListStrange) = (false, false)
        var end = pair.removal == nil ? await serve(over: socket) : await takeLeave(over: socket)
        ask = nil
        // Closed here over the relay's word: were it true, the source would let the pair go, and this link with it.
        if isSaidToBeClosed, end == .closedHere { end = .lost }
        if !Task.isCancelled { log.notice("A device's connection to the relay ended", error: end) }
        return end
    }

    private func serve(over socket: any RelaySocket) async -> RelayEnd {
        let connection = MachineRelayConnection(
            socket: socket,
            address: address,
            room: pair.room,
            identity: pair.identity,
            as: pair.machine,
            build: build,
            peer: pair.peer
        )
        let line = pushLine(over: connection)
        let end = await connection.serve { news in
            await self.heard(news, over: connection)
            if case .entered = news { await (try? self.engine())?.pushLineOpened(line, to: self.pair.device) }
        } beside: {
            for await transport in connection.transports { await self.accept(transport) }
        }
        await (try? engine())?.pushLineClosed(line.id, to: pair.device)
        return end
    }

    private nonisolated func pushLine(over connection: MachineRelayConnection) -> PushLine {
        let seal = PushSeal(room: pair.room)
        return PushLine(id: UUID()) { [pair, log] act, text, number in
            guard let sealed = try? seal.seal(text, from: pair.identity.link, to: pair.push),
                let body = PushBody(act, sealed: sealed)
            else { return log.error("A push is not sealed") }
            await connection.push(body, as: number)
        }
    }

    /// Not as a machine of a channel: a removed device gets no answer to a handshake either.
    private func takeLeave(over socket: any RelaySocket) async -> RelayEnd {
        let connection = PlainRelayConnection(
            socket: socket,
            address: address,
            room: pair.room,
            identity: pair.identity,
            as: .machine(pair.machine),
            build: build
        )
        return await connection.serve { await self.heard($0, over: connection) }
    }

    private func accept(_ transport: LinkTransport) async {
        guard !Task.isCancelled, let engine = try? engine() else { return await transport.close() }
        await engine.accept(transport, from: .device(pair.device))
    }

    private func heard(_ news: RelayNews, over connection: RelayConnection<some ChannelSide>) async {
        guard !isSaidToBeClosed else { return }
        switch news {
        case .entered(let welcome):
            await line.entered()
            log.notice("A device's connection to the relay is open")
            await entered(welcome) { await connection.ask($0) }
        case .servers(let keys):
            guard sentServers.first == keys else {
                if !isListStrange { log.error("The relay keeps another list of servers") }
                isListStrange = true
                return
            }
            sentServers.removeFirst()
            knownServers = keys
        case .closed:
            isSaidToBeClosed = true
            await source.heard(news, of: pair)
            return await connection.close()
        case .push(let reply): await (try? engine())?.pushReplied(reply, from: pair.device)
        case .presence, .tokenKept, .arrived: break
        }
        await source.heard(news, of: pair)
    }

    private func entered(_ welcome: RelayWelcome, _ ask: @escaping @Sendable (RelayRequest) async -> Void) async {
        guard case .mac = pair.machine else { return }
        self.ask = ask
        sentServers = []
        if welcome.created { knownServers = nil }
        if knownServers != servers { await sendServers(ask) }
        // After the list: a server that is not in it is a stranger and would never get the signature.
        if let removal = pair.removal { await ask(.remove(removal)) }
    }
}
