struct ByteQueue: Sendable {
    /// Dropping the taken bytes at every take would move the rest each time.
    private static let mostTaken = 256 * 1024

    private var storage: [UInt8] = []
    private var taken = 0

    var count: Int { storage.count - taken }
    var isEmpty: Bool { taken == storage.count }

    mutating func append(_ bytes: [UInt8]) {
        storage += bytes
    }

    mutating func removeFirst(_ most: Int) -> [UInt8] {
        let bytes = Array(storage[taken...].prefix(most))
        taken += bytes.count
        if isEmpty {
            storage = []
            taken = 0
        } else if taken >= Self.mostTaken {
            storage.removeFirst(taken)
            taken = 0
        }
        return bytes
    }
}
