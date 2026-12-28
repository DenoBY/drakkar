import DrakkarLink
import DrakkarModel

actor DeviceLink {
    private let pair: DevicePair
    private let source: any DevicePairSource
    private let line: RelayLine
    private let address: String
    private let log: DrakkarLog
    private let engine: EngineReach<any DevicesEngine>
    private var servers: [SigningPublicKey]
    private var knownServers: [SigningPublicKey]?
    private var sentServers: [[SigningPublicKey]] = []
    private var ask: (@Sendable (RelayRequest) async -> Void)?

    init(
        pair: DevicePair,
        source: any DevicePairSource,
        line: RelayLine,
        address: String,
        log: DrakkarLog,
        engine: EngineReach<any DevicesEngine>
    ) {
        self.pair = pair
        self.source = source
        self.line = line
        self.address = address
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
        let end = pair.removal == nil ? await serve(over: socket) : await takeLeave(over: socket)
        ask = nil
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
            peer: pair.peer
        )
        return await connection.serve { news in
            await self.heard(news) { await connection.ask($0) }
        } beside: {
            for await transport in connection.transports { await self.accept(transport) }
        }
    }

    /// Not as a machine of a channel: a removed device gets no answer to a handshake either.
    private func takeLeave(over socket: any RelaySocket) async -> RelayEnd {
        let connection = PlainRelayConnection(
            socket: socket,
            address: address,
            room: pair.room,
            identity: pair.identity,
            as: .machine(pair.machine)
        )
        return await connection.serve { news in
            await self.heard(news) { await connection.ask($0) }
        }
    }

    private func accept(_ transport: LinkTransport) async {
        guard !Task.isCancelled, let engine = try? engine() else { return await transport.close() }
        await engine.accept(transport, from: .device(pair.device))
    }

    private func heard(_ news: RelayNews, ask: @escaping @Sendable (RelayRequest) async -> Void) async {
        switch news {
        case .entered(let welcome):
            await line.entered()
            log.notice("A device's connection to the relay is open")
            await entered(welcome, ask)
        case .servers(let keys):
            if !sentServers.isEmpty, sentServers.removeFirst() == keys {
                knownServers = keys
            } else {
                log.error("The relay keeps another list of servers")
            }
        case .presence, .closed, .arrived: break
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
