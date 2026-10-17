import DrakkarCore

/// The saves of this app whose echo from the settings stream has not come back yet.
///
/// The stream sends every save back, late on a busy main thread: an echo of an older save applied
/// after a newer save would roll the newer one back, and a change made meanwhile would be built on
/// the old settings.
struct SettingsEchoes {
    private var pending: [Settings] = []

    /// Notes a save whose echo is still to come.
    mutating func saved(_ settings: Settings) {
        pending.append(settings)
    }

    /// Whether `received` from the stream should be applied: a change from elsewhere or the echo of
    /// the last save, not the echo of one a later save replaced.
    ///
    /// The stream may drop echoes it did not deliver in time, so one echo settles every save before it.
    mutating func shouldApply(_ received: Settings) -> Bool {
        guard let index = pending.firstIndex(of: received) else { return true }
        pending.removeFirst(index + 1)
        return pending.isEmpty
    }
}
