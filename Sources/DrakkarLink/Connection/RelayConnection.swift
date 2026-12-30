import DrakkarModel
import DrakkarProtocol

package typealias PhoneRelayConnection = RelayConnection<PhoneSide>
package typealias MachineRelayConnection = RelayConnection<MachineSide>
package typealias PlainRelayConnection = RelayConnection<PlainSide>

package actor RelayConnection<Side: ChannelSide> {
    private let socket: any RelaySocket
    private let origin = ContinuousClock.now
    private var core: RelayCore<Side>
    private var inlets: [ChannelNumber: ChannelInlet] = [:]
    private var openings: [ChannelNumber: CheckedContinuation<Result<LinkTransport, ChannelEnd>, Never>] = [:]
    private var senders: [ChannelNumber: [Sender]] = [:]
    private var closers: [Closer] = []
    private var isWriting = false
    private var tasks: [Task<Void, Never>] = []
    private var timer: (moment: Duration, task: Task<Void, Never>)?
    private var endWaiters: [CheckedContinuation<RelayEnd, Never>] = []
    private let wakeups: AsyncStream<Void>
    private let wake: AsyncStream<Void>.Continuation
    private let inbox = Inbox<RelayNews>(mostBytes: InboxLimit.news)
    private nonisolated let arrivals: AsyncStream<LinkTransport>
    private let arrival: AsyncStream<LinkTransport>.Continuation
    package private(set) var end: RelayEnd?

    package nonisolated var news: AsyncStream<RelayNews> { inbox.elements }

    private init(socket: any RelaySocket, core: RelayCore<Side>) {
        self.socket = socket
        self.core = core
        (wakeups, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        (arrivals, arrival) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        wake.finish()
        inbox.finish()
        arrival.finish()
        timer?.task.cancel()
        for inlet in inlets.values { inlet.finish(.connectionEnded) }
        let socket = socket
        Task { await socket.close() }
    }

    package func start() {
        guard tasks.isEmpty, end == nil else { return }
        let socket = socket
        let wakeups = wakeups
        tasks = [
            Task { [weak self] in
                for await event in socket.incoming {
                    guard await self?.received(event) == true else { return }
                }
                await self?.finish(.lost)
            },
            Task { [weak self] in
                for await _ in wakeups {
                    while let message = await self?.takeNext() {
                        // The reading tells why the socket closed.
                        do { try await socket.send(message) } catch { return }
                    }
                }
            },
        ]
        schedule(at: elapsed())
    }

    package func ask(_ request: RelayRequest) {
        guard end == nil else { return }
        core.ask(request)
        settle()
    }

    package func close() {
        finish(.closedHere)
    }

    package func ended() async -> RelayEnd {
        if let end { return end }
        return await withCheckedContinuation { endWaiters.append($0) }
    }

    private func received(_ event: RelaySocketEvent) -> Bool {
        guard end == nil else { return false }
        switch event {
        case .message(let message):
            do throws(RelayEnd) {
                try core.receive(message, at: elapsed())
            } catch {
                finish(error)
                return false
            }
            settle()
            return end == nil
        case .overflowed:
            finish(.overloaded)
            return false
        case .closed(let code):
            finish(RelayRefusal(rawValue: code).map(RelayEnd.refused) ?? .lost)
            return false
        }
    }

    private func takeNext() -> RelaySocketMessage? {
        guard end == nil else { return nil }
        // Asked for the next message: the ones before are at the socket.
        if !core.side.table.hasReplies { releaseClosers() }
        let now = elapsed()
        let message = core.next(at: now)
        isWriting = message != nil
        // The same moment for both: what was not ready for the writer is the timer's to wait for.
        settle(at: now, wakesWriter: false)
        return message
    }

    private func settle(at now: Duration? = nil, wakesWriter: Bool = true) {
        for news in core.takeNews() { tell(news) }
        var events = core.side.table.takeEvents()
        while !events.isEmpty {
            for event in events { take(event) }
            events = core.side.table.takeEvents()
        }
        guard end == nil else { return }
        resumeSenders()
        if wakesWriter { wake.yield() }
        schedule(at: now ?? elapsed())
    }

    private func take(_ event: ChannelEvent) {
        switch event {
        case .opened(let number): opened(number)
        case .received(let number, let bytes):
            if inlets[number]?.received(bytes) == false { core.side.table.end(number, .overloaded) }
        case .ended(let number, let reason): channelEnded(number, reason)
        case .arrived(let envelope): tell(.arrived(envelope))
        }
    }

    private func tell(_ news: RelayNews) {
        if !inbox.put(news, byteCount: news.byteCount) { finish(.overloaded) }
    }

    private func opened(_ number: ChannelNumber) {
        let inlet = ChannelInlet(number: number)
        inlets[number] = inlet
        let transport = LinkTransport(channel: inlet, connection: self)
        if let opening = openings.removeValue(forKey: number) {
            opening.resume(returning: .success(transport))
        } else {
            arrival.yield(transport)
        }
    }

    private func channelEnded(_ number: ChannelNumber, _ reason: ChannelEnd) {
        openings.removeValue(forKey: number)?.resume(returning: .failure(reason))
        inlets.removeValue(forKey: number)?.finish(reason)
    }

    private func resumeSenders() {
        for (number, waiting) in senders {
            senders[number] = waiting.filter { sender in
                let hasRoom = core.side.table.hasRoom(after: sender.end, on: number)
                guard hasRoom != false else { return true }
                sender.continuation.resume(returning: hasRoom == true)
                return false
            }
            if senders[number]?.isEmpty == true { senders[number] = nil }
        }
    }

    private func releaseClosers() {
        closers.removeAll { closer in
            guard !core.side.table.contains(closer.number) else { return false }
            closer.continuation.resume()
            return true
        }
    }

    private func finish(_ reason: RelayEnd) {
        guard end == nil else { return }
        end = reason
        timer?.task.cancel()
        timer = nil
        for inlet in inlets.values { inlet.finish(.connectionEnded) }
        inlets = [:]
        for opening in openings.values { opening.resume(returning: .failure(.connectionEnded)) }
        openings = [:]
        for sender in senders.values.joined() { sender.continuation.resume(returning: false) }
        senders = [:]
        for closer in closers { closer.continuation.resume() }
        closers = []
        inbox.finish()
        arrival.finish()
        wake.finish()
        for task in tasks { task.cancel() }
        tasks = []
        for waiter in endWaiters { waiter.resume(returning: reason) }
        endWaiters = []
        let socket = socket
        Task { await socket.close() }
    }

    private func schedule(at now: Duration) {
        guard end == nil, let moment = core.nextMoment(at: now) else {
            timer?.task.cancel()
            timer = nil
            return
        }
        // An earlier look finds nothing to do and asks again.
        if let timer, timer.moment <= moment { return }
        timer?.task.cancel()
        let deadline = origin + moment
        let task = Task { [weak self] in
            guard (try? await Task.sleep(until: deadline)) != nil else { return }
            await self?.tick(moment)
        }
        timer = (moment, task)
    }

    private func tick(_ moment: Duration) {
        guard end == nil, timer?.moment == moment else { return }
        timer = nil
        do throws(RelayEnd) { try core.expire(at: elapsed()) } catch { return finish(error) }
        settle()
    }

    private func elapsed() -> Duration { ContinuousClock.now - origin }
}

extension RelayConnection where Side == PhoneSide {
    package init(
        socket: any RelaySocket,
        address: String,
        room: RoomNumber,
        identity: LinkIdentity,
        version: String,
        cryptography: any LinkCryptography = SwiftCryptography()
    ) {
        let entry = RelayEntry(
            address: address,
            room: room,
            entrant: .phone(version: version),
            identity: identity,
            cryptography: cryptography,
            at: .zero
        )
        let side = PhoneSide(room: room, identity: identity, cryptography: cryptography)
        self.init(socket: socket, core: RelayCore(entry: entry, side: side))
    }

    package func openChannel(to machine: LinkPeer) async throws(ChannelEnd) -> LinkTransport {
        guard end == nil else { throw .connectionEnded }
        let number = try core.side.open(to: machine, at: elapsed())
        settle()
        return try await withTaskCancellationHandler {
            await withCheckedContinuation { openings[number] = $0 }
        } onCancel: {
            Task { await self.giveUp(number) }
        }.get()
    }

    private func giveUp(_ number: ChannelNumber) {
        guard end == nil else { return }
        core.side.giveUp(number, at: elapsed())
        settle()
    }
}

extension RelayConnection where Side == MachineSide {
    package init(
        socket: any RelaySocket,
        address: String,
        room: RoomNumber,
        identity: LinkIdentity,
        as machine: RelayMachine,
        build: String? = nil,
        peer: LinkPeer,
        cryptography: any LinkCryptography = SwiftCryptography()
    ) {
        let entry = RelayEntry(
            address: address,
            room: room,
            entrant: .machine(machine),
            build: build,
            identity: identity,
            cryptography: cryptography,
            at: .zero
        )
        let side = MachineSide(room: room, identity: identity, phone: peer, cryptography: cryptography)
        self.init(socket: socket, core: RelayCore(entry: entry, side: side))
    }

    package nonisolated var transports: AsyncStream<LinkTransport> { arrivals }

    package func push(_ body: PushBody, as number: ChannelNumber) {
        guard end == nil else { return }
        core.side.push(body, as: number)
        settle()
    }
}

extension RelayConnection where Side == PlainSide {
    package init(
        socket: any RelaySocket,
        address: String,
        room: RoomNumber,
        identity: LinkIdentity,
        as entrant: RelayEntrant,
        build: String? = nil,
        cryptography: any LinkCryptography = SwiftCryptography()
    ) {
        let entry = RelayEntry(
            address: address,
            room: room,
            entrant: entrant,
            build: build,
            identity: identity,
            cryptography: cryptography,
            at: .zero
        )
        self.init(socket: socket, core: RelayCore(entry: entry, side: PlainSide()))
    }

    package func send(_ envelope: Envelope) {
        guard end == nil else { return }
        core.side.table.reply(envelope)
        settle()
    }
}

extension RelayConnection: ChannelCarrier {
    func send(_ bytes: [UInt8], on number: ChannelNumber) async throws(TransportClosed) {
        guard end == nil, let last = core.side.table.offer(bytes, to: number) else { throw TransportClosed() }
        settle()
        guard core.side.table.hasRoom(after: last, on: number) != true else { return }
        let isAccepted = await withCheckedContinuation { continuation in
            senders[number, default: []].append(Sender(end: last, continuation: continuation))
            resumeSenders()
        }
        if !isAccepted { throw TransportClosed() }
    }

    func close(_ number: ChannelNumber) async {
        inlets[number]?.finish(.closedHere)
        guard end == nil else { return }
        core.side.table.close(number, at: elapsed())
        settle()
        _ = await TimeLimit.run(within: ChannelCore.closingLimit) { await self.sentAll(of: number) }
    }

    private func sentAll(of number: ChannelNumber) async {
        let table = core.side.table
        guard end == nil, isWriting || table.hasReplies || table.contains(number) else { return }
        await withCheckedContinuation { closers.append(Closer(number: number, continuation: $0)) }
    }
}

private struct Sender {
    var end: UInt64
    var continuation: CheckedContinuation<Bool, Never>
}

private struct Closer {
    var number: ChannelNumber
    var continuation: CheckedContinuation<Void, Never>
}
