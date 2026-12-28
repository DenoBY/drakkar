import DrakkarLink
import DrakkarModel

actor DeviceLink {
    private let pair: DevicePair
    private let parts: DeviceParts
    private let network: any RelayNetwork
    private let seams: DeviceLinkSeams
    private let log: DrakkarLog
    private let engine: EngineReach<any DevicesEngine>
    private var socket: (any RelaySocket)?
    private var pause: Task<Void, Never>?
    private var networkChanged = false
    private var toldFailure: RelayDialFailure?

    init(
        pair: DevicePair,
        parts: DeviceParts,
        network: any RelayNetwork,
        seams: DeviceLinkSeams,
        log: DrakkarLog,
        engine: EngineReach<any DevicesEngine>
    ) {
        self.pair = pair
        self.parts = parts
        self.network = network
        self.seams = seams
        self.log = log
        self.engine = engine
    }

    func run() async {
        let changes = network.changes()
        await withDiscardingTaskGroup { group in
            group.addTask {
                for await _ in changes { await self.changed() }
            }
            await hold()
            group.cancelAll()
        }
    }

    private func hold() async {
        var rule = RetryRule()
        while !Task.isCancelled {
            let (end, lived) = await connect()
            guard !Task.isCancelled else { return }
            await wait(rule.answer(to: end, lived: lived, random: seams.random()))
        }
    }

    private func changed() async {
        if let socket { return await socket.checkNow() }
        networkChanged = true
        pause?.cancel()
    }

    private func wait(_ answer: RetryRule.Answer) async {
        defer { networkChanged = false }
        guard !networkChanged else { return }
        let seams = seams
        let pause = Task {
            switch answer {
            case .after(let duration): await seams.pause(duration)
            case .never:
                let forever = AsyncStream<Void> { _ in }
                for await _ in forever {}
            }
        }
        self.pause = pause
        await withTaskCancellationHandler {
            await pause.value
        } onCancel: {
            pause.cancel()
        }
        self.pause = nil
    }

    private func connect() async -> (end: RelayEnd, lived: Duration) {
        let socket: any RelaySocket
        do {
            socket = try await network.open(seams.address, room: pair.room, through: await parts.proxy())
        } catch {
            told(error)
            return (error.end, .zero)
        }
        let connection = MachineRelayConnection(
            socket: socket,
            address: seams.address.host,
            room: pair.room,
            identity: pair.identity,
            as: pair.machine,
            peer: pair.peer
        )
        self.socket = socket
        defer { self.socket = nil }
        if networkChanged { await socket.checkNow() }
        networkChanged = false
        let opened = seams.now()
        let end = await withTaskCancellationHandler {
            await connection.start()
            return await serve(connection)
        } onCancel: {
            // swiftlint:disable:next unowned_task - a hop into the connection
            Task { await connection.close() }
        }
        return (end, seams.now() - opened)
    }

    private func serve(_ connection: MachineRelayConnection) async -> RelayEnd {
        // Both streams end with the connection, their last elements read: `closed` comes right before the end.
        await withDiscardingTaskGroup { group in
            group.addTask {
                for await transport in connection.transports { await self.accept(transport) }
            }
            group.addTask {
                for await news in connection.news { await self.heard(news) }
            }
        }
        let end = await connection.ended()
        if !Task.isCancelled { log.notice("A device's connection to the relay ended", error: end) }
        return end
    }

    private func accept(_ transport: LinkTransport) async {
        guard !Task.isCancelled, let engine = try? engine() else { return await transport.close() }
        await engine.accept(transport, from: .device(pair.device))
    }

    private func heard(_ news: RelayNews) async {
        if case .entered = news {
            toldFailure = nil
            log.notice("A device's connection to the relay is open")
        }
        await parts.pairs.heard(news, of: pair)
    }

    private func told(_ failure: RelayDialFailure) {
        // Once, not at every try: a server without root certificates would say it a thousand times a day.
        guard !Task.isCancelled, failure != toldFailure else { return }
        toldFailure = failure
        log.error("The relay is not reached", error: failure)
    }
}
