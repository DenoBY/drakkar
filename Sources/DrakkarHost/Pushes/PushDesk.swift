import DrakkarLink
import DrakkarModel
import DrakkarProtocol

/// What waits for the user or is news, and what each device was told of it: when a push goes, without the engine and by
/// the moments it is given.
struct PushDesk {
    enum Category: String, Codable, Sendable, CodingKeyRepresentable {
        case needsMe, done, automation
    }

    struct Item: Sendable {
        enum Source: Sendable {
            case ask(PendingAsk)
            case notice(HostNotice)
            case setup(SetupOfWorkspace)
        }

        let key: String
        let source: Source
        let category: Category
        /// Told whenever the user leaves, not only when it came after that.
        let waits: Bool
        var at: Timestamp
        /// `nil` from an earlier run of the host.
        let came: ContinuousClock.Instant?
        var settles: ContinuousClock.Instant?
    }

    struct Device: Codable, Hashable, Sendable {
        var settings: PushSettings
        /// Older news of a category stays untold: turned on, it would ring for the whole journal.
        var since: [Category: Timestamp]
        var sent: [String: Timestamp] = [:]
    }

    struct Push: Sendable {
        enum Act: Sendable {
            case show(Item)
            case withdraw([String])
        }

        let device: HostEngine.DeviceID
        let number: ChannelNumber
        let act: Act
    }

    enum Judgement {
        case tell, notNow, never
    }

    private struct Attempt {
        enum State {
            case underWay(until: ContinuousClock.Instant)
            case waits(until: ContinuousClock.Instant)
            case over
        }

        let at: Timestamp
        var failures = 0
        var state: State
    }

    private struct Told {
        let device: HostEngine.DeviceID
        let item: Item
        let at: Timestamp
        let until: ContinuousClock.Instant
    }

    private enum Moment {
        case now, later(ContinuousClock.Instant), never
    }

    /// Two sources tell of one question, and many a question is answered at once.
    static let settling: Duration = .seconds(2)
    /// A Mac needs as long to say that its user is there.
    static let startWait: Duration = .seconds(30)
    static let answerWait: Duration = .seconds(15)
    static let retries: [Duration] = [.seconds(30), .seconds(120), .seconds(600)]
    /// Apple lets an app have few silent pushes: what closes together goes in one.
    static let withdrawalWait: Duration = .seconds(5)
    static let mostWithdrawn = 32
    /// The relay remembers a push as long, for the device to say that it showed it.
    static let shownWait: Duration = .seconds(90)
    /// A device shows an older one without its text.
    static let lifetime: Duration = .seconds(12 * 3600)

    private(set) var devices: [HostEngine.DeviceID: Device]
    private(set) var items: [String: Item] = [:]
    private(set) var next: ContinuousClock.Instant?
    private var connected: Set<HostEngine.DeviceID> = []
    private var attempts: [HostEngine.DeviceID: [String: Attempt]] = [:]
    private var told: [ChannelNumber: Told] = [:]
    private var closed: [String: ContinuousClock.Instant] = [:]
    private(set) var userSeenAt: ContinuousClock.Instant?
    private let startsAt: ContinuousClock.Instant
    private let newNumber: @Sendable () -> ChannelNumber

    init(
        devices: [HostEngine.DeviceID: Device],
        startedAt: ContinuousClock.Instant,
        newNumber: @escaping @Sendable () -> ChannelNumber
    ) {
        self.devices = devices
        self.newNumber = newNumber
        startsAt = startedAt + Self.startWait
    }

    // MARK: - What there is to tell

    mutating func open(_ item: Item, at now: ContinuousClock.Instant) {
        var item = item
        // The same setup, told anew after the host's restart.
        if case .setup = item.source, now < startsAt,
            let sent = devices.values.compactMap({ $0.sent[item.key] }).min()
        {
            item.at = min(item.at, sent)
        }
        close(item.key, at: now)
        item.settles = item.came.map { $0 + Self.settling }
        items[item.key] = item
    }

    mutating func close(_ key: String, at now: ContinuousClock.Instant) {
        items[key] = nil
        closed[key] = now
        for device in attempts.keys { attempts[device]?[key] = nil }
    }

    mutating func settleAgain(_ key: String, at now: ContinuousClock.Instant) {
        items[key]?.settles = now + Self.settling
    }

    // MARK: - Who hears it

    mutating func set(_ settings: PushSettings, of device: HostEngine.DeviceID, at date: Timestamp) -> Bool {
        let kept = devices[device]
        guard kept?.settings != settings else { return false }
        var since = kept?.since ?? [:]
        let ringsSooner = kept?.settings.onlyAway == true && !settings.onlyAway
        for category in [Category.needsMe, .done, .automation] where settings.has(category) {
            if ringsSooner || kept?.settings.has(category) != true { since[category] = date }
        }
        devices[device] = Device(settings: settings, since: since, sent: kept?.sent ?? [:])
        return true
    }

    mutating func forget(_ device: HostEngine.DeviceID) -> Bool {
        attempts[device] = nil
        told = told.filter { $0.value.device != device }
        return devices.removeValue(forKey: device) != nil
    }

    mutating func connected(_ device: HostEngine.DeviceID) {
        connected.insert(device)
    }

    mutating func disconnected(_ device: HostEngine.DeviceID, at now: ContinuousClock.Instant) {
        connected.remove(device)
        for (key, attempt) in attempts[device] ?? [:] {
            guard case .underWay = attempt.state else { continue }
            attempts[device]?[key]?.state = .waits(until: now)
        }
    }

    mutating func userSeen(at moment: ContinuousClock.Instant) {
        userSeenAt = max(userSeenAt ?? moment, moment)
    }

    // MARK: - What goes now

    mutating func due(
        at now: ContinuousClock.Instant,
        date: Timestamp,
        judge: (Item) -> Judgement
    ) -> [Push] {
        next = nil
        guard !devices.isEmpty else { return [] }
        guard now >= startsAt else {
            next = startsAt
            return []
        }
        told = told.filter { $0.value.until > now }
        var judged: [String: Judgement] = [:]
        var pushes: [Push] = []
        for device in devices.keys where connected.contains(device) {
            for item in items.values.sorted(by: { ($0.at, $0.key) < ($1.at, $1.key) }) {
                switch moment(for: item, on: device, at: now) {
                case .never: continue
                case .later(let moment): wake(at: moment)
                case .now:
                    let judgement = judged[item.key] ?? judge(item)
                    judged[item.key] = judgement
                    guard judgement == .tell else { continue }
                    pushes.append(show(item, on: device, at: now, date: date))
                }
            }
            pushes += withdrawals(from: device, at: now)
        }
        for (key, judgement) in judged where judgement == .never { items[key] = nil }
        closed = closed.filter { key, _ in devices.values.contains { $0.sent[key] != nil } }
        return pushes
    }

    private mutating func wake(at moment: ContinuousClock.Instant) {
        next = min(next ?? moment, moment)
    }

    private mutating func moment(
        for item: Item,
        on device: HostEngine.DeviceID,
        at now: ContinuousClock.Instant
    ) -> Moment {
        guard let kept = devices[device], kept.settings.has(item.category),
            let since = kept.since[item.category], item.at >= since,
            kept.sent[item.key].map({ $0 < item.at }) ?? true
        else { return .never }
        if !item.waits {
            guard let came = item.came, now - came < Self.lifetime else { return .never }
            if kept.settings.onlyAway, let userSeenAt, came <= userSeenAt { return .never }
        }
        var moments: [ContinuousClock.Instant] = []
        if let settles = item.settles { moments.append(settles) }
        if kept.settings.onlyAway, let userSeenAt { moments.append(userSeenAt + UserPresence.awayAfter) }
        switch stateOfAttempt(at: item, on: device, now) {
        case .underWay(let moment), .waits(let moment): moments.append(moment)
        case .over: return .never
        case nil: break
        }
        guard let last = moments.max(), last > now else { return .now }
        return .later(last)
    }

    private mutating func stateOfAttempt(
        at item: Item,
        on device: HostEngine.DeviceID,
        _ now: ContinuousClock.Instant
    ) -> Attempt.State? {
        if case .underWay(let until) = attempts[device]?[item.key]?.state, until <= now {
            attemptFailed(item.key, on: device, at: now)
        }
        return attempts[device]?[item.key]?.state
    }

    private mutating func attemptFailed(
        _ key: String,
        on device: HostEngine.DeviceID,
        at now: ContinuousClock.Instant
    ) {
        guard var attempt = attempts[device]?[key] else { return }
        attempt.state =
            attempt.failures < Self.retries.count ? .waits(until: now + Self.retries[attempt.failures]) : .over
        attempt.failures += 1
        attempts[device]?[key] = attempt
    }

    private mutating func show(
        _ item: Item,
        on device: HostEngine.DeviceID,
        at now: ContinuousClock.Instant,
        date: Timestamp
    ) -> Push {
        let number = newNumber()
        var attempt = attempts[device]?[item.key] ?? Attempt(at: item.at, state: .over)
        attempt.state = .underWay(until: now + Self.answerWait)
        attempts[device, default: [:]][item.key] = attempt
        told[number] = Told(device: device, item: item, at: date, until: now + Self.shownWait)
        wake(at: now + Self.answerWait)
        return Push(device: device, number: number, act: .show(item))
    }

    private mutating func withdrawals(
        from device: HostEngine.DeviceID,
        at now: ContinuousClock.Instant
    ) -> [Push] {
        var over: [String] = []
        for key in (devices[device]?.sent.keys.sorted() ?? []) where isOver(key, on: device, at: now) {
            over.append(key)
        }
        guard let first = over.map({ (closed[$0] ?? startsAt) + Self.withdrawalWait }).min() else { return [] }
        guard first <= now else {
            wake(at: first)
            return []
        }
        for key in over { devices[device]?.sent[key] = nil }
        return stride(from: 0, to: over.count, by: Self.mostWithdrawn).map {
            let keys = Array(over[$0..<min($0 + Self.mostWithdrawn, over.count)])
            return Push(device: device, number: newNumber(), act: .withdraw(keys))
        }
    }

    /// Whether what the device shows under `key` is over, with nothing on its way there in its place.
    private mutating func isOver(
        _ key: String,
        on device: HostEngine.DeviceID,
        at now: ContinuousClock.Instant
    ) -> Bool {
        guard let item = items[key] else { return true }
        guard let sent = devices[device]?.sent[key], sent < item.at else { return false }
        if let settles = item.settles, settles > now {
            wake(at: settles)
            return false
        }
        if case .underWay = attempts[device]?[key]?.state { return false }
        return true
    }

    // MARK: - What came of it

    enum Outcome {
        case sent, shown(Item), failed, nothing
    }

    mutating func replied(
        _ reply: PushReply,
        to device: HostEngine.DeviceID,
        at now: ContinuousClock.Instant
    ) -> Outcome {
        guard let push = told[reply.channel], push.device == device else { return .nothing }
        let key = push.item.key
        let isCurrent = attempts[device]?[key]?.at == push.item.at
        switch reply.result {
        case .sent, .shown:
            let sent = devices[device]?.sent[key] ?? push.at
            devices[device]?.sent[key] = max(sent, push.at)
            if isCurrent { attempts[device]?[key] = nil }
            if items[key] == nil, closed[key] == nil { closed[key] = now }
            guard reply.result == .shown else { return .sent }
            told[reply.channel] = nil
            return .shown(push.item)
        // The push may have come all the same: the device's word of it is still waited for.
        case .later:
            if isCurrent { attemptFailed(key, on: device, at: now) }
        default:
            told[reply.channel] = nil
            if isCurrent { attempts[device]?[key]?.state = .over }
        }
        return .failed
    }
}

extension PushSettings {
    fileprivate func has(_ category: PushDesk.Category) -> Bool {
        switch category {
        case .needsMe: needsMe
        case .done: done
        case .automation: automation
        }
    }
}
