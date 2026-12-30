/// Hints for the screen, all but the signature in `closed`: the relay may lie.
package enum RelayNews: Sendable, Hashable {
    case entered(RelayWelcome)
    case presence(RelayMember, isOnline: Bool)
    case servers([SigningPublicKey])
    case closed(PairClosure)
    case push(PushReply)
    case tokenKept(Bool)
    case arrived(Envelope)

    var byteCount: Int {
        switch self {
        case .entered(let welcome): welcome.minApp.utf8.count + welcome.online.count * MachineUse.byteCount
        case .servers(let keys): keys.count * SigningUse.byteCount
        case .arrived(let envelope): Envelope.headerBytes + envelope.body.count
        case .push(let reply): ChannelUse.byteCount + reply.result.rawValue.utf8.count
        case .presence, .closed, .tokenKept: 0
        }
    }
}

struct RelayCore<Side: ChannelSide>: Sendable {
    private var entry: RelayEntry
    private var auth: String?
    private var pacer: Pacer?
    private var requests: [RelayRequest] = []
    private var news: [RelayNews] = []
    var side: Side

    init(entry: RelayEntry, side: Side) {
        self.entry = entry
        self.side = side
    }

    mutating func takeNews() -> [RelayNews] {
        defer { news = [] }
        return news
    }

    mutating func ask(_ request: RelayRequest) {
        requests.append(request)
    }

    mutating func receive(_ message: RelaySocketMessage, at now: Duration) throws(RelayEnd) {
        switch message {
        case .text(let text) where pacer == nil: try enter(text, at: now)
        case .text(let text): try hear(text)
        case .bytes(let bytes):
            guard pacer != nil, let envelope = Envelope(bytes) else { return }
            side.receive(envelope, at: now)
        }
    }

    private mutating func enter(_ text: String, at now: Duration) throws(RelayEnd) {
        switch try entry.receive(text) {
        case .say(let answer): auth = answer
        case .entered(let welcome):
            pacer = Pacer(welcome.limits, at: now)
            news.append(.entered(welcome))
        case .closed(let closure): news.append(.closed(closure))
        case .nothing: break
        }
    }

    private mutating func hear(_ text: String) throws(RelayEnd) {
        guard let reply = try? RelayReply(text) else { throw .violation }
        switch reply {
        case .presence(let member, let isOnline):
            news.append(.presence(member, isOnline: isOnline))
            if !isOnline { side.left(member) }
        case .servers(let keys): news.append(.servers(keys))
        case .closed(let closure): news.append(.closed(closure))
        case .push(let reply): news.append(.push(reply))
        case .tokenKept(let isKept): news.append(.tokenKept(isKept))
        case .other: break
        case .challenge, .welcome: throw .violation
        }
    }

    mutating func next(at now: Duration) -> RelaySocketMessage? {
        if let auth = auth.take() { return .text(auth) }
        guard pacer?.wait(at: now) == .zero else { return nil }
        let message: RelaySocketMessage
        if !requests.isEmpty {
            message = .text(requests.removeFirst().text)
        } else if let envelope = side.table.next(at: now) {
            message = .bytes(envelope.bytes)
        } else {
            return nil
        }
        pacer?.sent(message.byteCount, at: now)
        return message
    }

    mutating func expire(at now: Duration) throws(RelayEnd) {
        if pacer == nil, entry.deadline <= now { throw .notEntered }
        side.expire(at: now)
        side.table.expire(at: now)
    }

    func nextMoment(at now: Duration) -> Duration? {
        var moments = [side.handshakeDeadline, side.table.nextDeadline]
        if let pacer {
            let wait = pacer.wait(at: now)
            let hasMore = !requests.isEmpty || side.table.isReady(at: now)
            moments.append(hasMore && wait > .zero ? now + wait : side.table.nextMoment(at: now))
        } else {
            moments.append(entry.deadline)
        }
        return moments.compactMap(\.self).min()
    }
}
