#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a number read from a file or a call may be: arithmetic on one past it would overflow and stop the program.
package enum NumberBounds {
    package static let line = 0...1_000_000_000
    /// A `Double`, as a replica keeps a number, holds every one of them exactly.
    package static let task = 1...(1 << 52)
    package static let nextTask = 0...task.upperBound + 1
    /// Seconds since 1970, some three thousand years either way.
    static let date = -100_000_000_000.0...100_000_000_000.0
}

extension KeyedDecodingContainer {
    package func decode(_ bounds: ClosedRange<Int>, forKey key: Key) throws -> Int {
        try checked(decode(Int.self, forKey: key), in: bounds, forKey: key)
    }

    package func decodeIfPresent(_ bounds: ClosedRange<Int>, forKey key: Key) throws -> Int? {
        try decodeIfPresent(Int.self, forKey: key).map { try checked($0, in: bounds, forKey: key) }
    }

    package func decodeDate(forKey key: Key) throws -> Date {
        let date = try decode(Date.self, forKey: key)
        _ = try checked(date.timeIntervalSince1970, in: NumberBounds.date, forKey: key)
        return date
    }

    private func checked<Value>(_ value: Value, in bounds: ClosedRange<Value>, forKey key: Key) throws -> Value {
        guard bounds.contains(value) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Out of bounds")
        }
        return value
    }
}
