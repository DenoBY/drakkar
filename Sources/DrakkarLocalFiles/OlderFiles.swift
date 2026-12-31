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

/// The user's data files of a version older than this Drakkar reads, moved aside under a name of their own and told
/// of in the log.
package enum OlderFiles {
    private static let copyLife = Duration.seconds(30 * 24 * 60 * 60)
    private static let log = DrakkarLog(.storage)

    /// A link in place of the copy or of its folder stays: it may lead out of the data folder.
    static func removeExpired(_ copy: URL) {
        let path = PathKey.plain(copy)
        guard let found = try? FileManager.default.attributesOfItem(atPath: path),
            found[.type] as? FileAttributeType == .typeRegular,
            let placed = found[.modificationDate] as? Date,
            Duration.seconds(Date.now.timeIntervalSince(placed)) > copyLife
        else { return }
        let folder = PathKey.plain(copy.deletingLastPathComponent())
        let kind = try? FileManager.default.attributesOfItem(atPath: folder)[.type] as? FileAttributeType
        guard kind == .typeDirectory else { return }
        if unlink(path) == 0 {
            log.notice("An old copy of a data file was removed", detail: path)
        } else if errno != ENOENT {
            log.error("An old copy of a data file stays", detail: "\(path): \(ErrorText.of(errno: errno))")
        }
    }

    /// Moves `file`, of `version`, to `<name>.v<version>.old.<extension>` beside it, or `.old-2`, `.old-3`… when
    /// that is taken, and logs it.
    ///
    /// - Parameters:
    ///   - file: The file.
    ///   - version: Its version.
    ///   - hidden: Whether the name starts with a dot (``sibling(of:marked:hidden:)``).
    /// - Returns: Where it went; `nil` when it could not be moved.
    static func setAside(_ file: URL, version: Int, hidden: Bool) -> URL? {
        for attempt in 1...99 {
            let mark = attempt == 1 ? "old" : "old-\(attempt)"
            let target = sibling(of: file, marked: "v\(version).\(mark)", hidden: hidden)
            switch moveWithoutReplacing(file, to: target) {
            case 0:
                log.notice(
                    "A data file older than this Drakkar reads was set aside",
                    detail:
                        "\(file.path(percentEncoded: false)), version \(version), kept as \(target.lastPathComponent)"
                )
                return target
            case EEXIST: continue
            default: return nil
            }
        }
        return nil
    }

    /// `<name>.<mark>.<extension>` beside `file`, or `<name>.<mark>` for a file without an extension.
    ///
    /// - Parameters:
    ///   - file: The file.
    ///   - mark: What tells the sibling apart.
    ///   - hidden: Whether the name starts with a dot, so a listing of a folder of one file per element, which skips
    ///     such names, does not take it for an element.
    /// - Returns: The sibling's URL.
    static func sibling(of file: URL, marked mark: String, hidden: Bool) -> URL {
        let name = (hidden ? "." : "") + file.deletingPathExtension().lastPathComponent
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
