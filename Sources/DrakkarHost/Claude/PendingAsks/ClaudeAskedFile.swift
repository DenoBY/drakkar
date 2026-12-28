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

enum ClaudeAskedFile: Sendable, Hashable {
    case missing
    case text(String)
    /// Too large, no text, no regular file, or not read in time.
    case unread

    static let limit = 1024 * 1024
    private static let time = Duration.seconds(2)

    /// The path comes from the agent: a pipe or a device behind it is not read, and a disk that does not answer holds
    /// up no ask.
    static func read(_ path: String) async -> ClaudeAskedFile {
        await TimeLimit.run(within: time) { readNow(path) } ?? .unread
    }

    private static func readNow(_ path: String) -> ClaudeAskedFile {
        var info = stat()
        guard stat(path, &info) == 0 else {
            // A link to a file that is not there: what is written goes to another place than the path says.
            return errno == ENOENT && lstat(path, &info) != 0 ? .missing : .unread
        }
        // Looked at before it is opened too: opening alone does something to some devices.
        guard info.st_mode & S_IFMT == S_IFREG else { return .unread }
        let number = open(path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard number >= 0 else { return .unread }
        let file = Descriptor(number)
        guard fstat(number, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { return .unread }
        var content = Data()
        // Counted as it is read: the size some files tell is not theirs.
        while content.count <= limit {
            guard let piece = try? file.piece(upTo: 1 << 16) else { return .unread }
            if piece.isEmpty { return String(validating: content, as: UTF8.self).map { .text($0) } ?? .unread }
            content.append(piece)
        }
        return .unread
    }
}
