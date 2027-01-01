import DrakkarLink
import DrakkarModel

actor DeviceCodeLink {
    enum News: Sendable {
        case arrived(Envelope)
        case gone
    }

    private let line: RelayLine
    private let room: RoomNumber
    private let address: String
    private let build: String?
    private let identity: LinkIdentity
    private let entry = AsyncStream.makeStream(of: Bool.self)
    private var connection: PlainRelayConnection?
    private var wasLetIn = false
    private var isBurning = false

    init(room: RoomNumber, address: String, build: String?, identity: LinkIdentity, line: RelayLine) {
        self.room = room
        self.address = address
        self.build = build
        self.identity = identity
        self.line = line
    }

    func run(_ hear: @escaping @Sendable (News) async -> Void) async {
        await line.run {
            await self.use($0, hear)
        } goesOn: {
            await self.goesOn(after: $0, hear)
        }
        entry.continuation.finish()
    }

    func isLetIn() async -> Bool {
        for await isLetIn in entry.stream { return isLetIn }
        return false
    }

    func send(_ envelope: Envelope) async {
        await connection?.send(envelope)
    }

    func burn() async {
        isBurning = true
        await connection?.ask(.burn)
    }

    private func use(_ socket: any RelaySocket, _ hear: @escaping @Sendable (News) async -> Void) async -> RelayEnd {
        let connection = PlainRelayConnection(
            socket: socket,
            address: address,
            room: room,
            identity: identity,
            // Never again once let in: it would make the room anew after its time.
            as: .machine(.mac(creating: wasLetIn ? nil : .code)),
            build: build
        )
        self.connection = connection
        defer { self.connection = nil }
        if isBurning { await connection.ask(.burn) }
        return await connection.serve { await self.heard($0, hear) }
    }

    private func heard(_ news: RelayNews, _ hear: @Sendable (News) async -> Void) async {
        switch news {
        case .entered:
            wasLetIn = true
            await line.entered()
            entry.continuation.yield(true)
        case .arrived(let envelope): await hear(.arrived(envelope))
        case .presence, .servers, .closed, .push, .tokenKept: break
        }
    }

    private func goesOn(after end: RelayEnd, _ hear: @Sendable (News) async -> Void) async -> Bool {
        guard wasLetIn else { return false }
        switch end {
        case .refused(.closed), .refused(.unknownRoom), .refused(.alreadyUsed):
            await hear(.gone)
            return false
        default:
            return true
        }
    }
}
