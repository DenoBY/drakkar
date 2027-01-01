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

/// What is at a path inside a folder, no link on the way followed: neither a link git tracks nor one an agent puts in
/// place of a folder meanwhile leads out of it.
enum UnfollowedEntry {
    case file(Descriptor)
    case link(to: String)
    case other
    case missing

    private static let folderFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    static func find(_ path: String, in folder: URL) -> UnfollowedEntry {
        var names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // Git names a repository inside, which it does not look into, with a slash at the end.
        if names.last == "" { names.removeLast() }
        guard !names.contains(where: { ["", ".", ".."].contains($0) }), let name = names.popLast() else {
            return .missing
        }
        guard let holder = self.folder(names, in: folder) else { return .missing }
        return withExtendedLifetime(holder) { entry(name, in: holder.descriptor) }
    }

    static func folder(_ names: [String], in folder: URL) -> Descriptor? {
        let top = open(folder.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard top >= 0 else { return nil }
        var holder = Descriptor(top)
        for name in names {
            let next = openat(holder.descriptor, name, folderFlags)
            guard next >= 0 else { return nil }
            holder = Descriptor(next)
        }
        return holder
    }

    private static func entry(_ name: String, in folder: Int32) -> UnfollowedEntry {
        // Non-blocking: a FIFO there must not hold the call; a file reads the same.
        let descriptor = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return .missing }
            return linkDestination(name, in: folder).map(UnfollowedEntry.link) ?? .other
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            return .other
        }
        return .file(Descriptor(descriptor, size: Int(info.st_size)))
    }

    private static func linkDestination(_ name: String, in folder: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = readlinkat(folder, name, &buffer, buffer.count - 1)
        guard count >= 0 else { return nil }
        return String(validating: buffer.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
