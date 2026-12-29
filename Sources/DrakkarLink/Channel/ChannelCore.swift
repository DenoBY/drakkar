struct ChannelCore: Sendable {
    /// The relay drops a receiver with 5 MiB untaken, and all the machines of a phone share that.
    static let window = 512 * 1024
    /// Few enough that a full window is always told of, without a timer.
    static let reportStep = 128 * 1024
    static let buffer = ChannelMessage.mostBytes
    /// The relay counts messages, not only bytes: this many small ones go as they come, and each is made up for in
    /// `gathering`.
    static let spareMessages = 8
    static let gathering: Duration = .milliseconds(50)
    /// The pieces of one redraw come this close to each other.
    static let leastApart: Duration = .milliseconds(4)
    static let lifetime: Duration = .seconds(24 * 60 * 60)
    static let closingLimit: Duration = .seconds(5)

    enum Readiness: Sendable, Hashable {
        case now
        case at(Duration)
        case nothing
    }

    let number: ChannelNumber
    let machine: MachineID
    private var sending: CipherState
    private var receiving: CipherState
    private let openedAt: Duration
    private var queue = ByteQueue()
    private var offered: UInt64 = 0
    private var sent: UInt64 = 0
    private var acknowledged: UInt64 = 0
    private var received: UInt64 = 0
    private var reported: UInt64 = 0
    private var owesReport: Bool
    private var bytesSentAt: Duration?
    private var spareIsFullAt: Duration = .zero
    private(set) var closingDeadline: Duration?

    init(
        number: ChannelNumber,
        machine: MachineID,
        ciphers: (sending: CipherState, receiving: CipherState),
        speaksFirst: Bool,
        at now: Duration
    ) {
        self.number = number
        self.machine = machine
        (sending, receiving) = ciphers
        owesReport = speaksFirst
        openedAt = now
    }

    var isClosing: Bool { closingDeadline != nil }
    var isDrained: Bool { isClosing && queue.isEmpty }

    mutating func offer(_ bytes: [UInt8]) -> UInt64 {
        queue.append(bytes)
        offered += UInt64(bytes.count)
        return offered
    }

    func hasRoom(after end: UInt64) -> Bool {
        end <= sent + UInt64(Self.buffer)
    }

    mutating func close(at now: Duration) {
        if !isClosing { closingDeadline = now + Self.closingLimit }
    }

    func readiness(at now: Duration) -> Readiness {
        if owesReport { return .now }
        guard !queue.isEmpty else { return .nothing }
        let next = min(queue.count, ChannelMessage.mostBytes)
        guard sent - acknowledged + UInt64(next) <= UInt64(Self.window) else { return .nothing }
        guard next < ChannelMessage.mostBytes, !isClosing, let bytesSentAt else { return .now }
        let mayGo = max(bytesSentAt + Self.leastApart, spareIsFullAt - Self.gathering * (Self.spareMessages - 1))
        return mayGo <= now ? .now : .at(mayGo)
    }

    private mutating func bytesWereSent(at now: Duration) {
        bytesSentAt = now
        // Whole messages do not wait for the spare, so it is never owed more than all of it.
        let empty = now + Self.gathering * Self.spareMessages
        spareIsFullAt = min(max(spareIsFullAt, now) + Self.gathering, empty)
    }

    mutating func next(at now: Duration) throws(ChannelEnd) -> [UInt8]? {
        guard readiness(at: now) == .now else { return nil }
        try checkAge(at: now)
        let message: ChannelMessage
        if owesReport {
            owesReport = false
            reported = received
            message = .received(received)
        } else {
            let bytes = queue.removeFirst(ChannelMessage.mostBytes)
            sent += UInt64(bytes.count)
            bytesWereSent(at: now)
            message = .bytes(bytes)
        }
        do { return try sending.encrypt(message.text) } catch { throw .broken }
    }

    mutating func receive(_ sealed: [UInt8], at now: Duration) throws(ChannelEnd) -> [UInt8]? {
        try checkAge(at: now)
        let text: [UInt8]
        do { text = try receiving.decrypt(sealed[...]) } catch { throw .broken }
        switch try ChannelMessage(text) {
        case .bytes(let bytes):
            received += UInt64(bytes.count)
            if received - reported >= UInt64(Self.reportStep) { owesReport = true }
            return bytes
        case .received(let count):
            guard (acknowledged...sent).contains(count) else { throw .broken }
            acknowledged = count
            return nil
        }
    }

    private func checkAge(at now: Duration) throws(ChannelEnd) {
        guard now - openedAt < Self.lifetime else { throw .expired }
    }
}
