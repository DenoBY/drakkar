import DrakkarCore
import Foundation

/// Reads a file of the work tree that git could not merge, without following a link and in bounded memory;
/// writes its resolution the same way.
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
                piece = try handle.read(upToCount: pieceSize) ?? Data()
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
        guard let handle = openRegular(path) else { return false }
        guard let size = try? handle.seekToEnd(), size <= UInt64(limit), (try? handle.seek(toOffset: 0)) != nil else {
            return false
        }
        var scanner = ConflictMarkers.Scanner()
        while let piece = try? handle.read(upToCount: pieceSize), !piece.isEmpty {
            scanner.feed(piece)
            if scanner.found { return true }
        }
        return false
    }

    /// Writes `contents` over the regular file at `path`, keeping its mode, or creates it; a link, a folder
    /// or any other kind of file is refused, not followed or replaced.
    static func write(_ contents: Data, to path: String) throws {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        // Checked on the opened file before truncating it: any other kind of file is left as it is.
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EFTYPE) }
        guard ftruncate(descriptor, 0) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try handle.write(contentsOf: contents)
    }

    /// Opens `path` for reading when it is a regular file; the check is made on the opened file, so a
    /// link swapped in meanwhile is not followed.
    private static func openRegular(_ path: String) -> FileHandle? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}
