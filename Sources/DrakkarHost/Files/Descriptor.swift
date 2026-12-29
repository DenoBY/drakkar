#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// An open file, closed when the value goes: reads and writes on the descriptor itself, as FoundationEssentials
/// has no `FileHandle`.
final class Descriptor {
    let descriptor: Int32
    /// The size `fstat` gave when it was opened.
    let size: Int

    init(_ descriptor: Int32, size: Int = 0) {
        self.descriptor = descriptor
        self.size = size
    }

    deinit {
        close(descriptor)
    }

    /// The error `errno` names.
    static var lastError: POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    /// Reads up to `count` bytes; empty at the end of the file.
    func piece(upTo count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        while true {
            let taken = bytes.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, count) }
            if taken >= 0 { return Data(bytes.prefix(taken)) }
            guard errno == EINTR else { throw Self.lastError }
        }
    }

    /// Reads the rest of the file.
    func rest() throws -> Data {
        var data = Data()
        while true {
            let piece = try piece(upTo: 1 << 16)
            if piece.isEmpty { return data }
            data.append(piece)
        }
    }

    /// Reads the rest of the file; `nil` when it is larger than `limit`.
    func rest(atMost limit: Int) throws -> Data? {
        var data = Data()
        while data.count <= limit {
            let piece = try piece(upTo: min(1 << 16, limit + 1 - data.count))
            if piece.isEmpty { return data }
            data.append(piece)
        }
        return nil
    }

    /// Writes all of `data`.
    func writeAll(_ data: Data) throws {
        var offset = 0
        while offset < data.count {
            let written = data.withUnsafeBytes { buffer in
                write(descriptor, buffer.baseAddress.map { $0 + offset }, data.count - offset)
            }
            if written < 0 {
                guard errno == EINTR else { throw Self.lastError }
                continue
            }
            offset += written
        }
    }
}
