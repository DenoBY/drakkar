import DrakkarLink
import DrakkarModel

actor RelayLine {
    /// It may ask for less again, and nothing else would say so.
    private static let updatePause: Duration = .seconds(60 * 60)

    private let room: RelayRoom
    private let network: any RelayNetwork
    private let proxy: ConnectionProxySource
    private let seams: DeviceLinkSeams
    private let log: DrakkarLog
    private let engine: EngineReach<any DevicesEngine>
    private var socket: (any RelaySocket)?
    private var pause: Task<Void, Never>?
    private var networkChanged = false
    private var hurriedReturn = HurriedReturn()
    private var isIn = false
    private var isNamedAgain = false
    private var waitsToBeLetIn = false
    private var toldFailure: RelayDialFailure?

    init(
        to room: RelayRoom,
        over network: any RelayNetwork,
        proxy: @escaping ConnectionProxySource,
        seams: DeviceLinkSeams,
        log: DrakkarLog,
        engine: EngineReach<any DevicesEngine>
    ) {
        self.room = room
        self.network = network
        self.proxy = proxy
        self.seams = seams
        self.log = log
        self.engine = engine
    }

    func run(
        _ use: @escaping @Sendable (any RelaySocket) async -> RelayEnd,
        goesOn: @escaping @Sendable (RelayEnd) async -> Bool = { _ in true }
    ) async {
        let changes = network.changes()
        await withDiscardingTaskGroup { group in
            group.addTask {
                for await _ in changes { await self.changed() }
            }
            var rule = RetryRule()
            while !Task.isCancelled {
                let (end, lived) = await connect(use)
                let isTooOld = end == .refused(.updateRequired)
                if isTooOld { await found(tooOld: true) }
                guard !Task.isCancelled, await goesOn(end) else { break }
                waitsToBeLetIn = [.refused(.denied), .refused(.unknownRoom)].contains(end)
                let answer = rule.answer(to: end, lived: lived, random: seams.random())
                await wait(isTooOld ? .after(Self.updatePause * (1 + seams.random())) : answer, after: end)
                waitsToBeLetIn = false
            }
            group.cancelAll()
        }
    }

    func entered() async {
        toldFailure = nil
        isIn = true
        await found(tooOld: false)
    }

    private func found(tooOld isTooOld: Bool) async {
        await (try? engine())?.isolated { $0.devices?.relayFinds(tooOld: isTooOld, on: $0) }
    }

    /// A server may come before its Mac tells the relay of it: refused, it would wait a quarter of an hour.
    func namedAgain() {
        guard !isIn else { return }
        isNamedAgain = true
        if waitsToBeLetIn { pause?.cancel() }
    }

    private func changed() async {
        if let socket { return await check(socket) }
        networkChanged = true
        pause?.cancel()
    }

    private func check(_ socket: any RelaySocket) async {
        hurriedReturn.checked(at: seams.now())
        await socket.checkNow()
    }

    private func wait(_ answer: RetryRule.Answer, after end: RelayEnd) async {
        defer { networkChanged = false }
        let isHurried = hurriedReturn.skipsPause(after: end, at: seams.now())
        guard !networkChanged, !isHurried, !(waitsToBeLetIn && isNamedAgain) else { return }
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

    private func connect(
        _ use: @Sendable (any RelaySocket) async -> RelayEnd
    ) async -> (end: RelayEnd, lived: Duration) {
        isNamedAgain = false
        defer { isIn = false }
        let socket: any RelaySocket
        do {
            socket = try await network.open(seams.address, room: room, through: await proxy())
        } catch {
            told(error)
            return (error.end, .zero)
        }
        self.socket = socket
        defer { self.socket = nil }
        if networkChanged { await check(socket) }
        networkChanged = false
        let opened = seams.now()
        let end = await use(socket)
        return (end, seams.now() - opened)
    }

    private func told(_ failure: RelayDialFailure) {
        // Once, not at every try: a server without root certificates would say it a thousand times a day.
        guard !Task.isCancelled, failure != toldFailure else { return }
        toldFailure = failure
        log.error("The relay is not reached", error: failure)
    }
}

extension RelayConnection {
    /// Runs the connection until it ends; both streams end with it, their last elements read: `closed` comes right
    /// before the end.
    func serve(
        _ hear: @escaping @Sendable (RelayNews) async -> Void,
        beside work: @escaping @Sendable () async -> Void = {}
    ) async -> RelayEnd {
        await withTaskCancellationHandler {
            start()
            await withDiscardingTaskGroup { group in
                group.addTask { await work() }
                group.addTask {
                    for await news in self.news { await hear(news) }
                }
            }
            return await ended()
        } onCancel: {
            // swiftlint:disable:next unowned_task - a hop into the connection
            Task { await self.close() }
        }
    }
}
