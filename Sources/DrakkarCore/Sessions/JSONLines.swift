import Foundation

/// Splits bytes of a JSONL file into complete lines as they arrive.
///
/// Lines end at `\n` only: U+2028 and other separators can appear inside JSON strings.
package struct JSONLineSplitter: Sendable {
    /// Bytes after the last `\n`: the start of a line still being written.
    package private(set) var pending = Data()

    package init() {}

    /// Creates a splitter that resumes with `pending`, the start of a line from earlier bytes.
    package init(pending: Data) {
        self.pending = pending
    }

    /// Appends `chunk` and returns the lines it completes, without their `\n`.
    package mutating func append(_ chunk: Data) -> [Data] {
        let data = pending.isEmpty ? chunk : pending + chunk
        let ends = Self.newlineOffsets(in: data)
        var lines: [Data] = []
        lines.reserveCapacity(ends.count)
        var start = 0
        for end in ends {
            lines.append(data[data.startIndex + start..<data.startIndex + end])
            start = end + 1
        }
        pending = Data(data[(data.startIndex + start)...])
        return lines
    }

    /// Offsets of every `\n` in `data`, found with `memchr`: a generic search is several times slower.
    private static func newlineOffsets(in data: Data) -> [Int] {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return [] }
            var offsets: [Int] = []
            var offset = 0
            while offset < buffer.count,
                let found = memchr(base + offset, Int32(UInt8(ascii: "\n")), buffer.count - offset)
            {
                let newline = base.distance(to: UnsafeRawPointer(found))
                offsets.append(newline)
                offset = newline + 1
            }
            return offsets
        }
    }

    /// Returns the last line when the data did not end with `\n`, and resets the splitter.
    package mutating func finish() -> Data? {
        defer { pending = Data() }
        return pending.isEmpty ? nil : pending
    }

    /// Splits complete data into lines.
    package static func lines(in data: Data) -> [Data] {
        var splitter = JSONLineSplitter()
        var lines = splitter.append(data)
        if let last = splitter.finish() {
            lines.append(last)
        }
        return lines
    }
}

/// A JSON value of any shape, for fields whose type varies between versions of the writer.
package enum JSONValue: Sendable, Hashable, Decodable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    /// The value when it is a string.
    package var string: String? {
        if case .string(let value) = self { value } else { nil }
    }

    /// The value as text: strings as is, numbers and booleans printed, other shapes `nil`.
    package var text: String? {
        switch self {
        case .string(let value): value
        case .number(let value): Int(exactly: value).map(String.init) ?? String(value)
        case .bool(let value): String(value)
        case .array, .object, .null: nil
        }
    }
}

/// Coding key for any field name, so records can be read field by field.
package struct AnyKey: CodingKey {
    package var stringValue: String
    package var intValue: Int? { nil }

    package init(_ string: String) {
        stringValue = string
    }

    package init(stringValue: String) {
        self.stringValue = stringValue
    }

    package init?(intValue: Int) {
        nil
    }
}

extension KeyedDecodingContainer where Key == AnyKey {
    /// The field decoded as `type`, or `nil` when it is missing or has another shape.
    ///
    /// The JSONL format is unstable, so a field of an unexpected type drops that field, not the record.
    package func lenient<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        (try? decodeIfPresent(type, forKey: AnyKey(key))) ?? nil
    }
}

extension JSONDecoder {
    /// Decodes `type`, `nil` when the data is not valid JSON of that shape.
    package static func decodeLine<T: Decodable>(_ type: T.Type, from line: Data) -> T? {
        // A bad line is skipped: one broken record must not fail the whole transcript.
        try? JSONDecoder().decode(type, from: line)
    }
}
