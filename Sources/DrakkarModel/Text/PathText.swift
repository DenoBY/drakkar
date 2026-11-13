/// Paths taken apart and joined as the path methods of `NSString` do it.
///
/// Slashes in a row count as one and a trailing slash is dropped; FoundationEssentials has no `NSString`.
package enum PathText {
    /// Returns `name` joined to `path` by one slash, as `appendingPathComponent(_:)` does for a name without
    /// slashes.
    package static func appending(_ name: String, to path: String) -> String {
        let base = tidied(path)
        if name.isEmpty { return base }
        if base.isEmpty { return name }
        return base == "/" ? "/" + name : base + "/" + name
    }

    /// Returns `path` without its last part, as `deletingLastPathComponent` does: `/a/b` gives `/a`, `/a` gives
    /// `/`, `a` gives an empty path.
    package static func parent(of path: String) -> String {
        let tidy = tidied(path)
        guard tidy != "/" else { return tidy }
        let scalars = tidy.unicodeScalars
        guard let slash = scalars.lastIndex(of: "/") else { return "" }
        return slash == scalars.startIndex ? "/" : String(scalars[..<slash])
    }

    /// Returns the last part of `path`, as `lastPathComponent` does: `/a/b/` gives `b`, `/` gives `/`.
    package static func lastPart(of path: String) -> String {
        let tidy = tidied(path)
        let scalars = tidy.unicodeScalars
        guard tidy != "/", let slash = scalars.lastIndex(of: "/") else { return tidy }
        return String(scalars[scalars.index(after: slash)...])
    }

    /// `path` with each run of slashes made one and the trailing slash of all but `/` dropped.
    private static func tidied(_ path: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in path.unicodeScalars where !(scalar == "/" && scalars.last == "/") {
            scalars.append(scalar)
        }
        if scalars.count > 1, scalars.last == "/" { scalars.removeLast() }
        return String(scalars)
    }
}
