import Foundation

/// Reads the records of CSV text one at a time, as RFC 4180 has them and a little more leniently.
///
/// A field in quotes holds delimiters, line breaks and `""` for a quote; text after its closing quote stays
/// in the field. CRLF and LF both end a record, a byte-order mark is skipped, and blank lines are no records.
struct CSVScanner {
    private let bytes: UnsafeBufferPointer<UInt8>
    private let delimiter: UInt8
    private var index = 0
    /// The file line the reading is on, one-based.
    private var line = 1
    /// Bytes of the quoted field being read, kept between fields.
    private var scratch: [UInt8] = []

    private static let quote = UInt8(ascii: "\"")
    private static let newline = UInt8(ascii: "\n")
    private static let carriageReturn = UInt8(ascii: "\r")
    private static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// How a field ended.
    private enum End {
        case delimiter, line, text
    }

    init(_ bytes: UnsafeBufferPointer<UInt8>, delimiter: UInt8) {
        self.bytes = bytes
        self.delimiter = delimiter
        if bytes.starts(with: Self.byteOrderMark) { index = Self.byteOrderMark.count }
    }

    /// Reads the next record into `fields`.
    ///
    /// - Returns: The file line the record starts on; `nil` at the end of the text.
    mutating func next(into fields: inout [String]) -> Int? {
        while index < bytes.count {
            fields.removeAll(keepingCapacity: true)
            let start = line
            var end = End.delimiter
            while end == .delimiter {
                let field: String
                (field, end) = readField()
                fields.append(field)
            }
            if fields.count > 1 || fields.first?.isEmpty == false { return start }
        }
        return nil
    }

    private mutating func readField() -> (String, End) {
        if index < bytes.count, bytes[index] == Self.quote {
            index += 1
            return readQuoted()
        }
        let start = index
        while index < bytes.count, bytes[index] != delimiter, bytes[index] != Self.newline { index += 1 }
        var stop = index
        let endsLine = index == bytes.count || bytes[index] == Self.newline
        if stop > start, endsLine, bytes[stop - 1] == Self.carriageReturn { stop -= 1 }
        // Bytes that are not UTF-8 show as replacement characters rather than lose the whole field.
        // swiftlint:disable:next optional_data_string_conversion
        let field = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<stop]), as: UTF8.self)
        return (field, finishField())
    }

    /// Reads a field after its opening quote, up to the delimiter or line break after its closing one.
    private mutating func readQuoted() -> (String, End) {
        scratch.removeAll(keepingCapacity: true)
        var isOpen = true
        while index < bytes.count {
            let byte = bytes[index]
            if !isOpen, byte == delimiter || byte == Self.newline { break }
            if isOpen, byte == Self.quote {
                let isEscaped = index + 1 < bytes.count && bytes[index + 1] == Self.quote
                if isEscaped { scratch.append(Self.quote) }
                isOpen = isEscaped
                index += isEscaped ? 2 : 1
                continue
            }
            if byte == Self.newline { line += 1 }
            let isLineEnd =
                byte == Self.carriageReturn && (index + 1 == bytes.count || bytes[index + 1] == Self.newline)
            if !isLineEnd { scratch.append(byte) }
            index += 1
        }
        // swiftlint:disable:next optional_data_string_conversion
        let field = String(decoding: scratch, as: UTF8.self)
        return (field, finishField())
    }

    /// Steps over what ended a field.
    private mutating func finishField() -> End {
        guard index < bytes.count else { return .text }
        let byte = bytes[index]
        index += 1
        if byte == delimiter { return .delimiter }
        line += 1
        return .line
    }

    /// Counts each delimiter outside quotes in every record of the first `records`, skipping blank lines.
    ///
    /// - Returns: One count per ``CSVDelimiter/allCases`` for each record, in the text's order.
    static func delimiterCounts(in text: String, records: Int) -> [[Int]] {
        var text = text
        text.makeContiguousUTF8()
        let candidates = CSVDelimiter.allCases.map(\.byte)
        return text.utf8.withContiguousStorageIfAvailable { bytes in
            var result: [[Int]] = []
            var counts = Array(repeating: 0, count: candidates.count)
            var isQuoted = false
            var isBlank = true
            for byte in bytes {
                if byte == quote {
                    isQuoted.toggle()
                } else if byte == newline, !isQuoted {
                    if !isBlank { result.append(counts) }
                    guard result.count < records else { return result }
                    counts = Array(repeating: 0, count: candidates.count)
                    isBlank = true
                    continue
                } else if !isQuoted, let found = candidates.firstIndex(of: byte) {
                    counts[found] += 1
                }
                if byte != carriageReturn, byte != UInt8(ascii: " ") { isBlank = false }
            }
            if !isBlank, result.count < records { result.append(counts) }
            return result
        } ?? []
    }
}
