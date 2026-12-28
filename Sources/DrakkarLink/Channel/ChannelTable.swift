enum ChannelEvent: Sendable, Hashable {
    case opened(ChannelNumber)
    case received(ChannelNumber, [UInt8])
    case ended(ChannelNumber, ChannelEnd)
    case arrived(Envelope)
}

package struct ChannelTable: Sendable {
    /// Only a flood fills it, and a reply left out costs its sender a timeout.
    static let mostReplies = 64

    private var channels: [ChannelNumber: ChannelCore] = [:]
    private var turns: [ChannelNumber] = []
    private var replies: [Envelope] = []
    private var events: [ChannelEvent] = []

    mutating func takeEvents() -> [ChannelEvent] {
        defer { events = [] }
        return events
    }

    var hasReplies: Bool { !replies.isEmpty }

    func contains(_ number: ChannelNumber) -> Bool { channels[number] != nil }

    mutating func add(_ channel: ChannelCore) {
        channels[channel.number] = channel
        turns.append(channel.number)
        events.append(.opened(channel.number))
    }

    mutating func report(_ end: ChannelEnd, of number: ChannelNumber) {
        events.append(.ended(number, end))
    }

    mutating func reply(_ envelope: Envelope) {
        if replies.count < Self.mostReplies { replies.append(envelope) }
    }

    mutating func receive(_ sealed: [UInt8], on number: ChannelNumber, at now: Duration) {
        do throws(ChannelEnd) {
            if let bytes = try channels[number]?.receive(sealed, at: now) { events.append(.received(number, bytes)) }
        } catch {
            end(number, error)
        }
    }

    mutating func pass(_ envelope: Envelope) {
        events.append(.arrived(envelope))
    }

    mutating func deliver(_ bytes: [UInt8], of number: ChannelNumber) {
        events.append(.received(number, bytes))
    }

    mutating func offer(_ bytes: [UInt8], to number: ChannelNumber) -> UInt64? {
        guard channels[number]?.isClosing == false else { return nil }
        return channels[number]?.offer(bytes)
    }

    func hasRoom(after end: UInt64, on number: ChannelNumber) -> Bool? {
        channels[number]?.hasRoom(after: end)
    }

    mutating func close(_ number: ChannelNumber, at now: Duration) {
        channels[number]?.close(at: now)
        expire(at: now)
    }

    mutating func end(_ number: ChannelNumber, _ reason: ChannelEnd) {
        guard let channel = channels.removeValue(forKey: number) else { return }
        turns.removeAll { $0 == number }
        events.append(.ended(number, reason))
        switch reason {
        case .closedThere, .peerOffline, .connectionEnded, .notAnswered: break
        case .closedHere, .replaced, .broken, .expired, .overloaded:
            reply(Envelope(.noChannel, machine: channel.machine, channel: number))
        }
    }

    mutating func endAll(with machine: MachineID, _ reason: ChannelEnd) {
        for channel in channels.values where channel.machine == machine { end(channel.number, reason) }
    }

    func isOpen(_ number: ChannelNumber, with machine: MachineID) -> Bool {
        channels[number]?.machine == machine
    }

    mutating func next(at now: Duration) -> Envelope? {
        if !replies.isEmpty { return replies.removeFirst() }
        for number in turns where channels[number]?.readiness(at: now) == .now {
            do throws(ChannelEnd) {
                guard let body = try channels[number]?.next(at: now), let channel = channels[number] else { continue }
                turns.removeAll { $0 == number }
                turns.append(number)
                expire(at: now)
                return Envelope(.message, machine: channel.machine, channel: number, body: body)
            } catch {
                end(number, error)
                if !replies.isEmpty { return replies.removeFirst() }
            }
        }
        return nil
    }

    mutating func expire(at now: Duration) {
        for channel in channels.values {
            guard let deadline = channel.closingDeadline, channel.isDrained || deadline <= now else { continue }
            end(channel.number, .closedHere)
        }
    }

    func isReady(at now: Duration) -> Bool {
        !replies.isEmpty || channels.values.contains { $0.readiness(at: now) == .now }
    }

    func nextMoment(at now: Duration) -> Duration? {
        channels.values.flatMap { channel -> [Duration] in
            guard case .at(let moment) = channel.readiness(at: now) else { return [] }
            return [moment]
        }.min()
    }

    var nextDeadline: Duration? { channels.values.compactMap(\.closingDeadline).min() }
}
