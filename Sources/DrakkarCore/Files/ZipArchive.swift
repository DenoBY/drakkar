import Compression
import Foundation

/// A ZIP archive in memory, read through its central directory: stored and deflated parts, ZIP64 and parts written
/// with a data descriptor.
///
/// Sizes come from the central directory, never from local headers, which a streaming writer leaves empty. What a
/// part unpacks to is counted as it inflates, against a limit for the whole archive: the sizes the archive declares
/// are not trusted.
package struct ZipArchive: Sendable {
    /// A part of the archive, as its central directory describes it.
    package struct Entry: Sendable, Hashable {
        /// The part's path inside the archive: `xl/workbook.xml`.
        package let name: String
        let method: UInt16
        let flags: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    /// The parts in the order of the central directory.
    package let entries: [Entry]
    /// The bytes all parts read so far unpacked to.
    package private(set) var unpackedBytes = 0
    /// The bytes all parts may unpack to together.
    package let unpackLimit: Int
    private let data: Data
    /// Each part's index in ``entries`` by its name in lower case: part names in a package ignore case.
    private let index: [String: Int]

    /// Reads the central directory of `data`.
    ///
    /// - Parameters:
    ///   - data: The bytes of the archive.
    ///   - unpackLimit: The bytes all parts may unpack to together.
    /// - Throws: ``ZipError/notArchive`` without an end of central directory, ``ZipError/damaged(_:)`` when the
    ///   directory is cut short or points outside the file.
    package init(_ data: Data, unpackLimit: Int) throws(ZipError) {
        self.data = data
        self.unpackLimit = unpackLimit
        let directory = try Self.directory(in: data)
        var entries: [Entry] = []
        var offset = directory.offset
        for _ in 0..<directory.count {
            let entry = try Self.entry(in: data, at: &offset, directoryEnd: directory.offset + directory.size)
            entries.append(entry)
        }
        self.entries = entries
        var index: [String: Int] = [:]
        for (position, entry) in entries.enumerated() { index[entry.name.lowercased()] = position }
        self.index = index
    }

    /// Finds a part by its path, case ignored; a leading `/` is dropped.
    package func entry(named name: String) -> Entry? {
        let key = name.hasPrefix("/") ? String(name.dropFirst()) : name
        return index[key.lowercased()].map { entries[$0] }
    }

    /// Reads a part, stored or deflated.
    ///
    /// - Parameter entry: A part of this archive.
    /// - Returns: The part's bytes, unpacked.
    /// - Throws: ``ZipError/tooLarge`` as soon as the parts read so far unpack past ``unpackLimit``;
    ///   ``ZipError/damaged(_:)`` for a part cut short or that does not inflate; ``ZipError/unsupported(_:)`` for an
    ///   encrypted part or another compression method.
    package mutating func contents(of entry: Entry) throws(ZipError) -> Data {
        guard entry.flags & 1 == 0 else { throw .unsupported("\(entry.name) is encrypted") }
        let start = entry.localHeaderOffset
        guard data.littleEndian(UInt32.self, at: start) == Self.localHeaderSignature,
            let nameLength = data.littleEndian(UInt16.self, at: start + 26),
            let extraLength = data.littleEndian(UInt16.self, at: start + 28)
        else { throw .damaged("the local header of \(entry.name) is missing") }
        let dataStart = start + 30 + Int(nameLength) + Int(extraLength)
        let (dataEnd, overflow) = dataStart.addingReportingOverflow(entry.compressedSize)
        guard !overflow, dataEnd <= data.count else { throw .damaged("\(entry.name) is cut short") }
        let packed = data.subdata(in: (data.startIndex + dataStart)..<(data.startIndex + dataEnd))
        switch entry.method {
        case 0:
            try count(packed.count)
            return packed
        case 8:
            return try inflate(packed, name: entry.name)
        default:
            throw .unsupported("\(entry.name) uses compression method \(entry.method)")
        }
    }

    private mutating func count(_ bytes: Int) throws(ZipError) {
        unpackedBytes += bytes
        guard unpackedBytes <= unpackLimit else { throw .tooLarge }
    }

    /// Inflates raw deflate, counting each chunk against the limit as it comes.
    private mutating func inflate(_ packed: Data, name: String) throws(ZipError) -> Data {
        // Even an empty deflate stream takes two bytes.
        guard !packed.isEmpty else { throw .damaged("\(name) is cut short") }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else { throw .damaged("\(name) does not inflate") }
        defer { compression_stream_destroy(stream) }
        var inflation = Inflation(unpacked: unpackedBytes, limit: unpackLimit)
        let outcome = packed.withUnsafeBytes { source in inflation.run(stream, source: source) }
        unpackedBytes = inflation.unpacked
        switch outcome {
        case .done: return inflation.output
        case .cutShort: throw .damaged("\(name) is cut short")
        case .broken: throw .damaged("\(name) does not inflate")
        case .tooLarge: throw .tooLarge
        }
    }

    // MARK: - Central directory

    private static let localHeaderSignature: UInt32 = 0x0403_4B50
    private static let centralHeaderSignature: UInt32 = 0x0201_4B50
    private static let endSignature: UInt32 = 0x0605_4B50
    private static let zip64EndSignature: UInt32 = 0x0606_4B50
    private static let zip64LocatorSignature: UInt32 = 0x0706_4B50

    private struct Directory {
        var offset: Int
        var size: Int
        var count: Int
    }

    /// Finds the central directory through the end record, and the ZIP64 end record when there is one.
    private static func directory(in data: Data) throws(ZipError) -> Directory {
        guard let end = endRecord(in: data) else { throw .notArchive }
        guard let count16 = data.littleEndian(UInt16.self, at: end + 10),
            let size32 = data.littleEndian(UInt32.self, at: end + 12),
            let offset32 = data.littleEndian(UInt32.self, at: end + 16)
        else { throw .damaged("its end record is cut short") }
        var directory = Directory(offset: Int(offset32), size: Int(size32), count: Int(count16))
        if end >= 20, data.littleEndian(UInt32.self, at: end - 20) == zip64LocatorSignature {
            guard let zip64End = data.littleEndian(UInt64.self, at: end - 12).flatMap({ Int(exactly: $0) }),
                data.littleEndian(UInt32.self, at: zip64End) == zip64EndSignature,
                let count = data.littleEndian(UInt64.self, at: zip64End + 32).flatMap({ Int(exactly: $0) }),
                let size = data.littleEndian(UInt64.self, at: zip64End + 40).flatMap({ Int(exactly: $0) }),
                let offset = data.littleEndian(UInt64.self, at: zip64End + 48).flatMap({ Int(exactly: $0) })
            else { throw .damaged("its ZIP64 end record is missing") }
            directory = Directory(offset: offset, size: size, count: count)
        }
        let (directoryEnd, overflow) = directory.offset.addingReportingOverflow(directory.size)
        // Each entry takes at least 46 bytes: a count past that is a lie, and would only spin the loop.
        guard !overflow, directoryEnd <= data.count, directory.count <= directory.size / 46 else {
            throw .damaged("its central directory is cut short")
        }
        return directory
    }

    /// Finds the end of central directory record: the last one whose comment ends with the file.
    private static func endRecord(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let lowest = max(0, data.count - 22 - Int(UInt16.max))
        var offset = data.count - 22
        while offset >= lowest {
            if data.littleEndian(UInt32.self, at: offset) == endSignature,
                let comment = data.littleEndian(UInt16.self, at: offset + 20),
                offset + 22 + Int(comment) <= data.count
            {
                return offset
            }
            offset -= 1
        }
        return nil
    }

    /// Reads one central directory entry at `offset` and moves past it.
    private static func entry(in data: Data, at offset: inout Int, directoryEnd: Int) throws(ZipError) -> Entry {
        let start = offset
        guard start + 46 <= directoryEnd, data.littleEndian(UInt32.self, at: start) == centralHeaderSignature,
            let flags = data.littleEndian(UInt16.self, at: start + 8),
            let method = data.littleEndian(UInt16.self, at: start + 10),
            let compressed32 = data.littleEndian(UInt32.self, at: start + 20),
            let uncompressed32 = data.littleEndian(UInt32.self, at: start + 24),
            let nameLength = data.littleEndian(UInt16.self, at: start + 28).map(Int.init),
            let extraLength = data.littleEndian(UInt16.self, at: start + 30).map(Int.init),
            let commentLength = data.littleEndian(UInt16.self, at: start + 32).map(Int.init),
            let offset32 = data.littleEndian(UInt32.self, at: start + 42)
        else { throw .damaged("its central directory is cut short") }
        let nameStart = start + 46
        let extraStart = nameStart + nameLength
        offset = extraStart + extraLength + commentLength
        guard offset <= directoryEnd else { throw .damaged("its central directory is cut short") }
        let nameBytes = data[(data.startIndex + nameStart)..<(data.startIndex + extraStart)]
        // Names not flagged UTF-8 are code page 437, ASCII in the parts of a workbook.
        let name = String(bytes: nameBytes, encoding: .utf8) ?? String(bytes: nameBytes, encoding: .isoLatin1) ?? ""
        var sizes = Zip64Sizes(compressed: UInt64(compressed32), uncompressed: UInt64(uncompressed32))
        sizes.localHeaderOffset = UInt64(offset32)
        try sizes.read(extra: data, from: extraStart, length: extraLength)
        guard let compressed = Int(exactly: sizes.compressed), let uncompressed = Int(exactly: sizes.uncompressed),
            let local = Int(exactly: sizes.localHeaderOffset), data.count >= 30, local <= data.count - 30
        else { throw .damaged("the local header of \(name) is missing") }
        return Entry(
            name: name,
            method: method,
            flags: flags,
            compressedSize: compressed,
            uncompressedSize: uncompressed,
            localHeaderOffset: local
        )
    }
}

/// One part inflating: its output so far and what all parts unpacked to.
private struct Inflation {
    enum Outcome {
        case done
        case cutShort
        case broken
        case tooLarge
    }

    var unpacked: Int
    let limit: Int
    var output = Data()

    private static let chunk = 1 << 16

    /// Inflates `source` through an initialized decoding stream, a chunk at a time.
    mutating func run(_ stream: UnsafeMutablePointer<compression_stream>, source: UnsafeRawBufferPointer) -> Outcome {
        guard let base = source.bindMemory(to: UInt8.self).baseAddress else { return .cutShort }
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.chunk)
        defer { buffer.deallocate() }
        stream.pointee.src_ptr = base
        stream.pointee.src_size = source.count
        let finalize = Int32(bitPattern: COMPRESSION_STREAM_FINALIZE.rawValue)
        while true {
            stream.pointee.dst_ptr = buffer
            stream.pointee.dst_size = Self.chunk
            let status = compression_stream_process(stream, finalize)
            let produced = Self.chunk - stream.pointee.dst_size
            unpacked += produced
            guard unpacked <= limit else { return .tooLarge }
            output.append(buffer, count: produced)
            if let outcome = Self.outcome(status, produced: produced, sourceLeft: stream.pointee.src_size) {
                return outcome
            }
        }
    }

    /// Tells whether the stream has ended, and how; `nil` while it goes on.
    private static func outcome(_ status: compression_status, produced: Int, sourceLeft: Int) -> Outcome? {
        switch status {
        case COMPRESSION_STATUS_END: .done
        // Room was left in the buffer and no input is left: the stream stopped before its end.
        case COMPRESSION_STATUS_OK where produced < chunk && sourceLeft == 0: .cutShort
        case COMPRESSION_STATUS_OK: nil
        default: .broken
        }
    }
}

/// The sizes and offset of an entry, which the ZIP64 extra field replaces where the 32-bit ones are all ones.
private struct Zip64Sizes {
    var compressed: UInt64
    var uncompressed: UInt64
    var localHeaderOffset: UInt64 = 0

    private static let marker = UInt64(UInt32.max)

    /// Takes the 64-bit values of the extra field `0x0001`, present only for the fields that overflowed, in order.
    mutating func read(extra data: Data, from start: Int, length: Int) throws(ZipError) {
        var offset = start
        let end = start + length
        while offset + 4 <= end {
            guard let id = data.littleEndian(UInt16.self, at: offset),
                let size = data.littleEndian(UInt16.self, at: offset + 2).map(Int.init)
            else { return }
            let body = offset + 4
            offset = body + size
            guard id == 1, offset <= end else { continue }
            var field = body
            for keyPath in [\Zip64Sizes.uncompressed, \.compressed, \.localHeaderOffset]
            where self[keyPath: keyPath] == Self.marker {
                guard field + 8 <= offset, let value = data.littleEndian(UInt64.self, at: field) else {
                    throw .damaged("its ZIP64 extra field is cut short")
                }
                self[keyPath: keyPath] = value
                field += 8
            }
        }
    }
}

/// Why a ZIP archive does not read.
package enum ZipError: Error, Sendable, Hashable {
    /// No end of central directory: the bytes are no ZIP archive.
    case notArchive
    /// The archive is cut short or broken; the reason names the part: `xl/workbook.xml is cut short`.
    case damaged(String)
    /// The archive uses what this reader does not: encryption, another compression method.
    case unsupported(String)
    /// The parts read so far unpack to more than the limit.
    case tooLarge
}

extension Data {
    /// Reads a little-endian integer at a byte offset from the start, or `nil` past the end.
    func littleEndian<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T? {
        let size = MemoryLayout<T>.size
        guard offset >= 0, offset <= count - size else { return nil }
        var value: T = 0
        let base = startIndex + offset
        for byte in 0..<size { value |= T(self[base + byte]) << (8 * byte) }
        return value
    }
}
