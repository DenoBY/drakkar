import Synchronization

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

/// The user's data files of a version older than this Drakkar reads, moved aside under a name of their own, and the one
/// listener who tells the user: the app on a Mac, the host on a server.
///
/// Files are read in many places of a process, the first of them before anyone listens; those set aside wait for the
/// listener.
package enum OlderFiles {
    /// A file set aside.
    package struct SetAside: Sendable, Hashable {
        /// Where the file was.
        package let file: URL
        /// The version it states.
        package let version: Int
        /// Where it is now.
        package let keptAs: URL

        package init(file: URL, version: Int, keptAs: URL) {
            self.file = file
            self.version = version
            self.keptAs = keptAs
        }
    }

    private struct Listening {
        var waiting: [SetAside] = []
        var tell: (@Sendable (SetAside) -> Void)?
    }

    private static let listening = Mutex(Listening())

    /// Hands `tell` every file set aside from now on, and those set aside before; a later call replaces it.
    package static func listen(_ tell: @escaping @Sendable (SetAside) -> Void) {
        let waiting = listening.withLock { listening in
            listening.tell = tell
            defer { listening.waiting = [] }
            return listening.waiting
        }
        waiting.forEach(tell)
    }

    /// Moves `file`, of `version`, to `<name>.v<version>.old.<extension>` beside it, or `.old-2`, `.old-3`… when
    /// that is taken, and tells the listener.
    ///
    /// - Returns: Where it went; `nil` when it could not be moved.
    static func setAside(_ file: URL, version: Int) -> URL? {
        for attempt in 1...99 {
            let mark = attempt == 1 ? "old" : "old-\(attempt)"
            let target = sibling(of: file, marked: "v\(version).\(mark)")
            switch moveWithoutReplacing(file, to: target) {
            case 0:
                let record = SetAside(file: file, version: version, keptAs: target)
                let tell = listening.withLock { listening in
                    if listening.tell == nil { listening.waiting.append(record) }
                    return listening.tell
                }
                tell?(record)
                return target
            case EEXIST: continue
            default: return nil
            }
        }
        return nil
    }

    /// `<name>.<mark>.<extension>` beside `file`, or `<name>.<mark>` for a file without an extension.
    static func sibling(of file: URL, marked mark: String) -> URL {
        let name = file.deletingPathExtension().lastPathComponent
        let ext = file.pathExtension
        return file.deletingLastPathComponent().appending(
            path: ext.isEmpty ? "\(name).\(mark)" : "\(name).\(mark).\(ext)",
            directoryHint: .notDirectory
        )
    }

    /// Renames `file` to `target` unless `target` is there: `0`, or the `errno` that stopped it.
    private static func moveWithoutReplacing(_ file: URL, to target: URL) -> Int32 {
        let from = file.path(percentEncoded: false)
        let to = target.path(percentEncoded: false)
        if link(from, to) == 0 {
            return unlink(from) == 0 || errno == ENOENT ? 0 : errno
        }
        let failure = errno
        // A file system without hard links: the check and the rename are two steps, which only this process takes.
        guard failure == EPERM || failure == ENOTSUP || failure == EXDEV else { return failure }
        if access(to, F_OK) == 0 { return EEXIST }
        return rename(from, to) == 0 ? 0 : errno
    }
}
