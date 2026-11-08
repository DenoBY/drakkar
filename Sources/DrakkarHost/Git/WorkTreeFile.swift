import DrakkarModel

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

/// Reads a file of the work tree that git could not merge, without following a link and in bounded memory;
/// writes its resolution the same way, only over the file it was made against.
enum WorkTreeFile {
    /// What the file says of its conflict.
    enum TextState: Equatable {
        /// A text file without conflict markers.
        case resolved
        /// A text file that still holds conflict markers.
        case marked
        /// No regular file (gone, a link, a folder, a device) or a binary one: no edit of it resolves anything.
        case unreadable
    }

    /// Bytes read at a time.
    private static let pieceSize = 1 << 20
    /// Bytes git looks at for a NUL to call a file binary.
    private static let binaryProbe = 8000

    /// Reads the whole file, as a stream, for its state.
    static func textState(at path: String) -> TextState {
        guard let handle = openRegular(path) else { return .unreadable }
        var scanner = ConflictMarkers.Scanner()
        var probed = 0
        while true {
            let piece: Data
            do {
                piece = try handle.piece(upTo: pieceSize)
            } catch {
                return .unreadable
            }
            if piece.isEmpty { break }
            if probed < binaryProbe {
                if piece.prefix(binaryProbe - probed).contains(0) { return .unreadable }
                probed += piece.count
            }
            scanner.feed(piece)
            if scanner.found { return .marked }
        }
        return .resolved
    }

    /// Returns true when the regular file at `path`, no larger than `limit`, holds conflict markers; a
    /// link, a folder, a missing or a larger file holds none.
    static func hasMarkers(at path: String, limit: Int) -> Bool {
        guard let handle = openRegular(path), handle.size <= limit else { return false }
        var scanner = ConflictMarkers.Scanner()
        while let piece = try? handle.piece(upTo: pieceSize), !piece.isEmpty {
            scanner.feed(piece)
            if scanner.found { return true }
        }
        return false
    }

    /// Returns the bytes of the regular file at `path`; `nil` for a link, a folder, any other kind of file,
    /// a missing one or one that cannot be read.
    static func contents(at path: String) -> Data? {
        guard let handle = openRegular(path) else { return nil }
        return try? handle.rest()
    }

    /// Writes `contents` over the regular file at `path`, keeping its mode, only while it still holds
    /// `expected`; with `expected` `nil`, creates it only while there is none.
    ///
    /// The file is compared and written through one descriptor opened without following a link, so only
    /// a write in the moment between the two goes unseen.
    /// - Returns: False when the file is no longer `expected`: it changed, went, or a link or another kind
    ///   of file took its place; nothing is written then.
    /// - Throws: `POSIXError` when the file could not be opened, read or written.
    static func replace(with contents: Data, expecting expected: Data?, at path: String) throws -> Bool {
        guard let expected else { return try create(contents, at: path) }
        let descriptor = open(path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            // Gone, or a link or a folder in its place.
            if [ENOENT, ELOOP, EISDIR].contains(errno) { return false }
            throw Descriptor.lastError
        }
        let handle = Descriptor(descriptor)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Descriptor.lastError }
        guard info.st_mode & S_IFMT == S_IFREG, try handle.rest() == expected else { return false }
        guard ftruncate(descriptor, 0) == 0, lseek(descriptor, 0, SEEK_SET) == 0 else { throw Descriptor.lastError }
        try handle.writeAll(contents)
        return true
    }

    /// Creates the file at `path` with `contents`; false when anything is there already.
    private static func create(_ contents: Data, at path: String) throws -> Bool {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            if errno == EEXIST { return false }
            throw Descriptor.lastError
        }
        try Descriptor(descriptor).writeAll(contents)
        return true
    }

    /// Opens `path` for reading when it is a regular file; the check is made on the opened file, so a
    /// link swapped in meanwhile is not followed.
    private static func openRegular(_ path: String) -> Descriptor? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            return nil
        }
        return Descriptor(descriptor, size: Int(info.st_size))
    }
}

/// An open file, closed when the value goes: reads and writes on the descriptor itself, as FoundationEssentials
/// has no `FileHandle`.
private final class Descriptor {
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
