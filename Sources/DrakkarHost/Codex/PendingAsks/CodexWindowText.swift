/// What the user left in a tab's window that is nowhere else: a text at its prompt, messages it keeps until the turn is
/// over.
///
/// The hooks tell of a message sent, never of one kept: what was typed into a running turn may be there until the agent
/// rested a while and no other message came.
struct CodexWindowText: Sendable {
    enum Room: Hashable, Sendable {
        case free
        case after(Duration)
        case taken
    }

    static let sendingLimit = Duration.seconds(1)

    private var isUnsent: Bool
    private var mayBeKept = false
    private var isRunning = false
    private var restsSince: ContinuousClock.Instant?

    /// - Parameter isNew: False for a window that was there before the host, which may hold anything.
    init(isNew: Bool = true) {
        isUnsent = !isNew
    }

    mutating func typed(at now: ContinuousClock.Instant) {
        settle(at: now)
        isUnsent = true
        if isRunning || left(at: now) != nil { mayBeKept = true }
    }

    mutating func sent(at now: ContinuousClock.Instant) {
        runs(at: now)
        isUnsent = false
    }

    mutating func runs(at now: ContinuousClock.Instant) {
        settle(at: now)
        isRunning = true
        restsSince = nil
    }

    mutating func rests(at now: ContinuousClock.Instant) {
        guard isRunning else { return }
        isRunning = false
        restsSince = now
    }

    /// Codex puts the messages it kept back at its prompt.
    mutating func interrupted() {
        if mayBeKept { isUnsent = true }
        mayBeKept = false
    }

    mutating func room(at now: ContinuousClock.Instant) -> Room {
        settle(at: now)
        if isUnsent { return .taken }
        guard mayBeKept else { return .free }
        return left(at: now).map(Room.after) ?? .taken
    }

    private mutating func settle(at now: ContinuousClock.Instant) {
        if restsSince != nil, left(at: now) == nil { mayBeKept = false }
    }

    private func left(at now: ContinuousClock.Instant) -> Duration? {
        guard let restsSince else { return nil }
        let left = Self.sendingLimit - (now - restsSince)
        return left > .zero ? left : nil
    }
}
