import DrakkarProtocol

/// The answers on streams a device's connection has not taken whole.
struct UnreadAnswers {
    private var bytes: [UInt32: Int] = [:]

    var count: Int { bytes.count }

    /// A stream that stays open counts with no bytes.
    mutating func add(_ stream: UInt32, size: Int = 0) { bytes[stream] = size }

    mutating func taken(_ stream: UInt32) { bytes[stream] = nil }

    /// Whether an answer of `size` may wait beside those of every connection of its device; one alone always may, or
    /// the device could never have it.
    static func mayAdd(_ size: Int, to answers: [Self]) -> Bool {
        let unread = answers.flatMap(\.bytes.values).reduce(0, +)
        return unread == 0 || unread + size <= DeviceRights.mostUnreadBytes
    }
}
