#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Path comparison that ignores a trailing slash and symlinks such as `/var` → `/private/var`.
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
}
