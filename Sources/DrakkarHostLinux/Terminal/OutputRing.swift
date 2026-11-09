/// The last bytes a session's program wrote, by their offset in all it ever wrote: a client that comes back
/// still inside them gets only what it missed.
struct OutputRing {
    /// The bytes it keeps: a client that missed more gets a snapshot instead.
    static let defaultCapacity = 8 * 1024 * 1024

    private var storage: [UInt8]
    private let capacity: Int
    /// The offset after the last byte written, which is how many the program wrote.
    private(set) var end: UInt64 = 0

    init(capacity: Int = Self.defaultCapacity) {
        self.capacity = capacity
        storage = []
        storage.reserveCapacity(capacity)
    }

    /// The offset of the oldest byte kept.
    var start: UInt64 { end - UInt64(min(storage.count, capacity)) }

    mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !bytes.isEmpty else { return }
        // While it fills, a byte's index is its offset; once full, its offset modulo the capacity.
        let room = min(capacity - storage.count, bytes.count)
        storage.append(contentsOf: bytes.prefix(room))
        let rest = bytes[room...]
        let kept = rest.suffix(capacity)
        overwrite(kept, from: end + UInt64(room + rest.count - kept.count))
        end += UInt64(bytes.count)
    }

    /// The bytes from `offset` to the end, `nil` when the oldest of them is no longer kept or `offset` is past
    /// the end.
    func bytes(from offset: UInt64) -> [UInt8]? {
        guard offset >= start, offset <= end else { return nil }
        let count = Int(end - offset)
        guard count > 0 else { return [] }
        if storage.count < capacity { return Array(storage[(storage.count - count)...]) }
        let first = Int(offset % UInt64(capacity))
        if first + count <= capacity { return Array(storage[first..<(first + count)]) }
        return Array(storage[first...]) + Array(storage[..<(first + count - capacity)])
    }

    /// Writes into a full ring, the byte at offset `at` going to `at % capacity`.
    private mutating func overwrite(_ bytes: Slice<UnsafeBufferPointer<UInt8>>, from at: UInt64) {
        guard !bytes.isEmpty else { return }
        var position = Int(at % UInt64(capacity))
        var rest = bytes
        while !rest.isEmpty {
            let run = min(rest.count, capacity - position)
            storage.replaceSubrange(position..<(position + run), with: rest.prefix(run))
            rest = rest.dropFirst(run)
            position = 0
        }
    }
}
