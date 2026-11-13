import DrakkarModel
import DrakkarProtocol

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

/// An entry of a move's pack: a line of JSON, then `size` bytes.
struct MovePackEntry: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// The commits of the branch the other machine lacks, a `git bundle`.
        case bundle
        /// The index against the commit, `git diff --cached --binary`.
        case index
        /// A file of the working copy, its bytes.
        case file
        /// A link of the working copy, the bytes of its target.
        case link
        /// A path of the commit the working copy no longer has.
        case deleted
    }

    var kind: Kind
    /// The path in the workspace, or in the agent's folder of the sessions; none for a bundle or the index.
    var path: String?
    /// The permission bits of a file.
    var mode: UInt32?
    var size: UInt64

    /// The first line of a pack: what it is, and its format.
    static let signature = Array("drakkar-move 1\n".utf8)
}

/// Writes a move's pack, hashing it on the way.
final class MovePackWriter {
    private let file: Descriptor
    private var hasher: any SHA256Hashing
    private var size: UInt64 = 0

    /// Starts the pack at `url`, replacing what was there, hashed by `sha256`.
    init(at url: URL, sha256: SHA256Source) throws {
        hasher = sha256()
        let descriptor = open(url.path(percentEncoded: false), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Descriptor.lastError }
        file = Descriptor(descriptor)
        try write(Data(MovePackEntry.signature))
    }

    /// Adds an entry that holds `bytes`.
    func add(_ kind: MovePackEntry.Kind, path: String? = nil, mode: UInt32? = nil, bytes: Data) throws {
        try header(MovePackEntry(kind: kind, path: path, mode: mode, size: UInt64(bytes.count)))
        try write(bytes)
    }

    /// Adds an entry that holds the bytes of the file at `source`, read as they are now.
    func add(_ kind: MovePackEntry.Kind, path: String? = nil, mode: UInt32? = nil, file source: URL) throws {
        let descriptor = open(source.path(percentEncoded: false), O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw Descriptor.lastError }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            close(descriptor)
            throw Descriptor.lastError
        }
        let reader = Descriptor(descriptor, size: Int(info.st_size))
        try header(MovePackEntry(kind: kind, path: path, mode: mode, size: UInt64(info.st_size)))
        var left = UInt64(info.st_size)
        while left > 0 {
            let piece = try reader.piece(upTo: Int(min(left, 1 << 20)))
            // The file shrank while it was read: the pack would no longer read as entries.
            guard !piece.isEmpty else { throw POSIXError(.EIO) }
            try write(piece)
            left -= UInt64(piece.count)
        }
    }

    /// Ends the pack.
    ///
    /// - Returns: Its size and hash.
    func finish() -> MovePackage {
        MovePackage(size: size, sha256: hasher.finalizeHex())
    }

    private func header(_ entry: MovePackEntry) throws {
        var line = try JSONEncoder().encode(entry)
        line.append(UInt8(ascii: "\n"))
        try write(line)
    }

    private func write(_ data: Data) throws {
        try file.writeAll(data)
        data.withUnsafeBytes { hasher.update($0) }
        size += UInt64(data.count)
    }
}

/// Reads a move's pack entry by entry.
final class MovePackReader {
    private let file: Descriptor
    private var buffer: [UInt8] = []

    /// Opens the pack at `url`.
    ///
    /// - Throws: `MoveRefusal.damaged` for a file that is no pack.
    init(at url: URL) throws {
        let descriptor = open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw Descriptor.lastError }
        file = Descriptor(descriptor)
        guard try line() == Array(MovePackEntry.signature.dropLast()) else { throw MoveRefusal.damaged }
    }

    /// The next entry, whose bytes must be read with ``bytes(of:)`` or ``copy(_:to:)`` before the one after it;
    /// `nil` at the end.
    func next() throws -> MovePackEntry? {
        let header = try line()
        guard !header.isEmpty else { return nil }
        guard let entry = try? JSONDecoder().decode(MovePackEntry.self, from: Data(header)) else {
            throw MoveRefusal.damaged
        }
        return entry
    }

    /// The bytes of `entry`.
    func bytes(of entry: MovePackEntry) throws -> Data {
        var data = Data()
        try read(entry.size) { data.append($0) }
        return data
    }

    /// Writes the bytes of `entry` to `descriptor`.
    func copy(_ entry: MovePackEntry, to descriptor: Descriptor) throws {
        try read(entry.size) { try descriptor.writeAll($0) }
    }

    private func read(_ count: UInt64, into body: (Data) throws -> Void) throws {
        var left = count
        if !buffer.isEmpty {
            let taken = Int(min(UInt64(buffer.count), left))
            try body(Data(buffer.prefix(taken)))
            buffer.removeFirst(taken)
            left -= UInt64(taken)
        }
        while left > 0 {
            let piece = try file.piece(upTo: Int(min(left, 1 << 20)))
            guard !piece.isEmpty else { throw MoveRefusal.damaged }
            try body(piece)
            left -= UInt64(piece.count)
        }
    }

    /// The bytes up to the next newline, without it; empty at the end of the file.
    private func line() throws -> [UInt8] {
        while true {
            if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                defer { buffer.removeFirst(newline + 1) }
                return Array(buffer[..<newline])
            }
            let piece = try file.piece(upTo: 1 << 16)
            guard !piece.isEmpty else {
                guard buffer.isEmpty else { throw MoveRefusal.damaged }
                return []
            }
            buffer += piece
        }
    }
}

extension MovePackage {
    /// The size and hash, by `sha256`, of the file at `url`, read now.
    static func of(_ url: URL, sha256: SHA256Source) throws -> MovePackage {
        let descriptor = open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw Descriptor.lastError }
        let file = Descriptor(descriptor)
        var hasher = sha256()
        var size: UInt64 = 0
        while true {
            let piece = try file.piece(upTo: 1 << 20)
            if piece.isEmpty { break }
            piece.withUnsafeBytes { hasher.update($0) }
            size += UInt64(piece.count)
        }
        return MovePackage(size: size, sha256: hasher.finalizeHex())
    }
}
