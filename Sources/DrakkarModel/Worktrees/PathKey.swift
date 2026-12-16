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

    /// Returns the key two spellings of one folder share: links resolved as far as the path exists, `/private`
    /// dropped before the folders macOS links into it, no trailing slash; a gone folder keeps the key it had.
    package static func normalized(_ url: URL) -> String {
        let standard = url.standardizedFileURL.path(percentEncoded: false)
        guard standard.hasPrefix("/") else { return plain(standard) }
        return withoutPrivate(real(standard))
    }

    /// Returns `path` without a trailing slash, as git and the agents record a working directory; `/` stays.
    package static func plain(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Returns ``plain(_:)`` of the path of `url`.
    package static func plain(_ url: URL) -> String {
        plain(url.path(percentEncoded: false))
    }

    /// Returns ``plain(_:)`` of `url` with `.` and `..` taken out by the text, without the disk: the key of a
    /// path compared as it is written.
    package static func standard(_ url: URL) -> String {
        plain(url.standardizedFileURL)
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

    /// Returns ``real(_:)`` of `path`.
    package static func real(_ path: String) -> String {
        if let resolved = realIfPresent(path) { return resolved }
        let path = plain(path)
        guard let slash = path.lastIndex(of: "/") else { return path }
        let parent = slash == path.startIndex ? "/" : String(path[..<slash])
        guard parent != path else { return path }
        return joined(real(parent), String(path[path.index(after: slash)...]))
    }

    /// Returns `folder` and `name` joined by one slash.
    package static func joined(_ folder: String, _ name: String) -> String {
        guard !name.isEmpty else { return folder }
        return folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }
}
