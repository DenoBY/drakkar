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

/// Path comparison: keys that ignore a trailing slash and symlinks such as `/var` → `/private/var`, and whether one
/// path lies in another, without the disk.
package enum PathKey {
    /// The folders macOS links into `/private`.
    private static let privateLinks = ["/private/var/", "/private/tmp/", "/private/etc/"]

    package static func normalized(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        // Foundation drops `/private` only from paths that exist; a missing workspace keeps git's
        // `/private/var/…` while its model, read when it existed, says `/var/…`.
        if privateLinks.contains(where: { path.hasPrefix($0) }) {
            path.removeFirst("/private".count)
        }
        return path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    }

    /// The path of an existing file or folder with every link resolved, as the system spells it (`/private/var/…`
    /// on macOS); `nil` when it is not there.
    package static func canonical(_ url: URL) -> String? {
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The path `url` leads to with every link followed, as ``canonical(_:)`` spells it, for the part of it that
    /// exists; the rest, a broken link included, as it is.
    package static func canonicalOfExistingPart(_ url: URL) -> String {
        if let real = canonical(url) { return real }
        guard url.pathComponents.count > 1 else { return url.path(percentEncoded: false) }
        let parent = canonicalOfExistingPart(url.deletingLastPathComponent())
        return (parent.hasSuffix("/") ? parent : parent + "/") + url.lastPathComponent
    }
}
