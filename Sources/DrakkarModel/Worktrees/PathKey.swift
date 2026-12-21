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

/// The one place paths are spelled and compared: without a trailing slash, with links resolved, as the key that
/// ignores `/var` → `/private/var`, under `~`, and whether one path lies in another.
package enum PathKey {
    /// The folders macOS links into `/private`.
    private static let privateLinks = ["/private/var/", "/private/tmp/", "/private/etc/"]

    /// Returns the key two spellings of one folder share: no trailing slash, `/private` dropped before the folders
    /// macOS links into it, links resolved only when the whole path exists here.
    ///
    /// A path that is not here keys by its text: it may be another machine's (`/home` is a link on macOS), which
    /// this disk must not respell; a path known to be on this machine keys by ``local(_:)``.
    package static func normalized(_ url: URL) -> String {
        let standard = standard(url)
        guard standard.hasPrefix("/"), let real = realIfPresent(standard) else { return withoutPrivate(standard) }
        return withoutPrivate(real)
    }

    package static func normalized(_ path: String) -> String {
        normalized(URL(filePath: path, directoryHint: .isDirectory))
    }

    /// Returns the key of a path on this machine's own disk: as ``normalized(_:)``, with the links of the part
    /// that exists resolved, so a gone folder under a linked one keeps the key it had.
    package static func local(_ url: URL) -> String {
        withoutPrivate(real(standard(url)))
    }

    package static func local(_ path: String) -> String {
        local(URL(filePath: path, directoryHint: .isDirectory))
    }

    /// Returns `path` without trailing slashes, as git and the agents record a working directory; `/` stays.
    package static func plain(_ path: String) -> String {
        guard path.hasSuffix("/") else { return path }
        guard let last = path.lastIndex(where: { $0 != "/" }) else { return "/" }
        return String(path[...last])
    }

    /// Returns ``plain(_:)`` of the path of `url`.
    package static func plain(_ url: URL) -> String {
        plain(url.path(percentEncoded: false))
    }

    /// Returns ``plain(_:)`` of `url` with `.` and `..` taken out by the text: the key of a path of this
    /// machine as it is written. macOS drops `/private` where the short path is on its disk, so a path of another
    /// machine takes ``lexical(_:)``.
    package static func standard(_ url: URL) -> String {
        plain(url.standardizedFileURL)
    }

    package static func standard(_ path: String) -> String {
        standard(URL(filePath: path, directoryHint: .isDirectory))
    }

    /// Returns `path` without the `/private` macOS puts before `/var`, `/tmp` and `/etc`.
    package static func withoutPrivate(_ path: String) -> String {
        guard path.hasPrefix("/private/"), privateLinks.contains(where: { path.hasPrefix($0) }) else { return path }
        return String(path.dropFirst("/private".count))
    }

    /// Returns the path of an existing file or folder with every link resolved, as the system spells it
    /// (`/private/var/…` on macOS); `nil` when it is not there.
    package static func realIfPresent(_ url: URL) -> String? {
        realIfPresent(url.path(percentEncoded: false))
    }

    /// Returns ``realIfPresent(_:)`` of `path`.
    package static func realIfPresent(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Returns the path `url` leads to with every link followed, as ``realIfPresent(_:)`` spells it, for the part
    /// of it that exists, the rest, a broken link included, as it is; no trailing slash.
    ///
    /// Lexical steps are left to the system: a caller that wants `..` taken out by the text standardizes first.
    package static func real(_ url: URL) -> String {
        real(url.path(percentEncoded: false))
    }

    /// Returns ``real(_:)`` of `url` with `.` and `..` taken out by the text first, as ``standard(_:)`` does.
    package static func real(standardizing url: URL) -> String {
        real(url.standardizedFileURL)
    }

    /// Returns ``real(_:)`` of `path`.
    package static func real(_ path: String) -> String {
        if let resolved = realIfPresent(path) { return resolved }
        let path = plain(path)
        guard let slash = path.lastIndex(of: "/") else { return path }
        let parent = slash == path.startIndex ? "/" : String(path[..<slash])
        guard parent != path else { return path }
        return joined(real(parent), String(path[path.index(after: slash)...]))
    }

    /// Returns `path` from the root with repeated slashes, `.` and `..` taken out by the text, without the disk; `..`
    /// at the root stays there and a relative path is read from the root.
    package static func lexical(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    package static func lexical(_ url: URL) -> String {
        lexical(url.path(percentEncoded: false))
    }

    /// Returns `path` with a leading `~` read as `home`, as a shell reads it: `~` is the home and `~/x` lies in it;
    /// `~user` and any other path stay as they are.
    package static func expandingTilde(_ path: String, home: String) -> String {
        guard path == "~" || path.hasPrefix("~/") else { return path }
        let home = plain(home)
        guard path != "~" else { return home }
        return (home.hasSuffix("/") ? home : home + "/") + path.dropFirst(2)
    }

    /// Returns ``expandingTilde(_:home:)`` of a path typed on this machine, where `~name` is the home of that user
    /// here; a user this machine does not know leaves the path as it is.
    package static func expandingTilde(_ path: String, localHome home: String) -> String {
        guard path.hasPrefix("~") else { return path }
        let user = path.dropFirst().prefix { $0 != "/" }
        guard !user.isEmpty else { return expandingTilde(path, home: home) }
        guard let userHome = self.home(ofUser: String(user)) else { return path }
        return userHome + path.dropFirst(user.count + 1)
    }

    private static func home(ofUser name: String) -> String? {
        var entry = passwd()
        var found: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16384)
        guard getpwnam_r(name, &entry, &buffer, buffer.count, &found) == 0, found != nil, let home = entry.pw_dir
        else { return nil }
        return String(cString: home)
    }

    /// Returns `folder` and `name` joined by one slash.
    package static func joined(_ folder: String, _ name: String) -> String {
        guard !name.isEmpty else { return folder }
        return folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }
}
