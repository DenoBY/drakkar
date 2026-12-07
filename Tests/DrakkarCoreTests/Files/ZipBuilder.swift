import Compression
import Foundation

/// Writes small ZIP archives for tests: stored or deflated parts, data descriptors, ZIP64 records.
struct ZipBuilder {
    enum Method {
        case store
        case deflate
    }

    struct Part {
        var name: String
        var data: Data
        var method: Method
        /// The sizes and checksum follow the data instead of standing in the local header, as streaming writers do.
        var descriptor: Bool
        /// Compressed bytes cut off at the end of the part.
        var cut: Int
    }

    private(set) var parts: [Part] = []
    /// Writes 64-bit sizes and offsets in extra fields and a ZIP64 end record.
    var zip64 = false

    mutating func add(
        _ name: String,
        _ text: String,
        method: Method = .deflate,
        descriptor: Bool = false,
        cut: Int = 0
    ) {
        add(name, Data(text.utf8), method: method, descriptor: descriptor, cut: cut)
    }

    mutating func add(_ name: String, _ data: Data, method: Method = .deflate, descriptor: Bool = false, cut: Int = 0) {
        parts.append(Part(name: name, data: data, method: method, descriptor: descriptor, cut: cut))
    }

    func build() -> Data {
        var archive = Data()
        var directory = Data()
        for part in parts {
            let packed = part.method == .store ? part.data : Self.deflate(part.data)
            let body = packed.dropLast(part.cut)
            let crc = Self.crc32(part.data)
            let offset = archive.count
            let name = Data(part.name.utf8)
            let flags: UInt16 = part.descriptor ? 8 : 0
            let method: UInt16 = part.method == .store ? 0 : 8
            var local = Data()
            local.append(le: UInt32(0x0403_4B50))
            local.append(le: UInt16(45))
            local.append(le: flags)
            local.append(le: method)
            local.append(le: UInt32(0))
            let localExtra = zip64 ? Self.zip64Extra([UInt64(part.data.count), UInt64(packed.count)]) : Data()
            if part.descriptor {
                local.append(contentsOf: [UInt8](repeating: 0, count: 12))
            } else {
                local.append(le: crc)
                local.append(le: zip64 ? UInt32.max : UInt32(packed.count))
                local.append(le: zip64 ? UInt32.max : UInt32(part.data.count))
            }
            local.append(le: UInt16(name.count))
            local.append(le: UInt16(localExtra.count))
            archive.append(local + name + localExtra)
            archive.append(body)
            if part.descriptor {
                archive.append(le: UInt32(0x0807_4B50))
                archive.append(le: crc)
                if zip64 {
                    archive.append(le: UInt64(packed.count))
                    archive.append(le: UInt64(part.data.count))
                } else {
                    archive.append(le: UInt32(packed.count))
                    archive.append(le: UInt32(part.data.count))
                }
            }
            let extra =
                zip64 ? Self.zip64Extra([UInt64(part.data.count), UInt64(packed.count), UInt64(offset)]) : Data()
            directory.append(le: UInt32(0x0201_4B50))
            directory.append(le: UInt16(45))
            directory.append(le: UInt16(45))
            directory.append(le: flags)
            directory.append(le: method)
            directory.append(le: UInt32(0))
            directory.append(le: crc)
            directory.append(le: zip64 ? UInt32.max : UInt32(packed.count))
            directory.append(le: zip64 ? UInt32.max : UInt32(part.data.count))
            directory.append(le: UInt16(name.count))
            directory.append(le: UInt16(extra.count))
            directory.append(contentsOf: [UInt8](repeating: 0, count: 6))
            directory.append(le: UInt32(0))
            directory.append(le: zip64 ? UInt32.max : UInt32(offset))
            directory.append(name + extra)
        }
        let directoryOffset = archive.count
        archive.append(directory)
        if zip64 {
            let zip64End = archive.count
            archive.append(le: UInt32(0x0606_4B50))
            archive.append(le: UInt64(44))
            archive.append(le: UInt16(45))
            archive.append(le: UInt16(45))
            archive.append(le: UInt32(0))
            archive.append(le: UInt32(0))
            archive.append(le: UInt64(parts.count))
            archive.append(le: UInt64(parts.count))
            archive.append(le: UInt64(directory.count))
            archive.append(le: UInt64(directoryOffset))
            archive.append(le: UInt32(0x0706_4B50))
            archive.append(le: UInt32(0))
            archive.append(le: UInt64(zip64End))
            archive.append(le: UInt32(1))
        }
        archive.append(le: UInt32(0x0605_4B50))
        archive.append(le: UInt32(0))
        archive.append(le: zip64 ? UInt16.max : UInt16(parts.count))
        archive.append(le: zip64 ? UInt16.max : UInt16(parts.count))
        archive.append(le: zip64 ? UInt32.max : UInt32(directory.count))
        archive.append(le: zip64 ? UInt32.max : UInt32(directoryOffset))
        archive.append(le: UInt16(0))
        return archive
    }

    private static func zip64Extra(_ values: [UInt64]) -> Data {
        var extra = Data()
        extra.append(le: UInt16(1))
        extra.append(le: UInt16(values.count * 8))
        for value in values { extra.append(le: value) }
        return extra
    }

    /// Deflates raw, without a zlib header, as ZIP stores it.
    static func deflate(_ data: Data) -> Data {
        let capacity = data.count + 1024
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                guard let targetBase = target.bindMemory(to: UInt8.self).baseAddress,
                    let sourceBase = source.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                return compression_encode_buffer(targetBase, capacity, sourceBase, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return output.prefix(written)
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { crc, byte in crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
    }
}

extension Data {
    mutating func append<T: FixedWidthInteger>(le value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
