#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Whether a path lies in a folder, compared as given, component by component, without the disk: `/a/bc` is not
/// inside `/a/b`, `/` holds every absolute path, repeated and trailing slashes and `.` steps do not count.
///
/// A `..` step on either side puts the path in no folder, so it never reaches out of one; a check that refuses
/// what lies in a folder takes `..` out first. A caller that follows links resolves them in both paths first. An
/// absolute path never lies in a relative folder, nor the other way round, and an empty string is no path: it
/// holds nothing and lies in nothing.
extension PathKey {
    /// Returns true when `path` is `folder` itself or lies inside it.
    package static func isWithin(_ path: String, _ folder: String) -> Bool {
        remainder(of: path, in: folder) != nil
    }

    /// Returns true when `path` lies inside `folder`, not `folder` itself.
    package static func isStrictlyInside(_ path: String, _ folder: String) -> Bool {
        remainder(of: path, in: folder)?.isFolder == false
    }

    /// Returns `path` from `folder` as it is spelled there (`b/c.txt` of `/a/b/c.txt` in `/a`): empty for
    /// `folder` itself, `nil` when it is not within `folder`.
    package static func relative(_ path: String, to folder: String) -> String? {
        guard let rest = remainder(of: path, in: folder) else { return nil }
        return rest.isFolder ? "" : String(path[rest.start...])
    }

    /// Returns `path` with `home` written as `~` when it is that home or lies inside it (`~/x`), as it is
    /// otherwise; a home at the root, which stands for none known, shortens nothing.
    ///
    /// `home` is the home of the machine the path is on: this Mac's home shortens no server's path.
    package static func tilde(_ path: String, home: String) -> String {
        guard !isWithin("/", home), let inner = relative(path, to: home) else { return path }
        return inner.isEmpty ? "~" : "~/" + inner
    }

    /// Returns ``tilde(_:home:)`` with the home as a URL, `nil` when the machine's home is not known.
    package static func tilde(_ path: String, home: URL?) -> String {
        guard let home else { return path }
        return tilde(path, home: home.path(percentEncoded: false))
    }

    /// Returns ``tilde(_:home:)`` of the path of `url`, without a trailing slash.
    package static func tilde(_ url: URL, home: URL?) -> String {
        tilde(plain(url), home: home)
    }

    private static func remainder(of path: String, in folder: String) -> (start: String.Index, isFolder: Bool)? {
        guard !path.isEmpty, !folder.isEmpty, isAbsolute(path) == isAbsolute(folder) else { return nil }
        var outer = Components(folder)
        var inner = Components(path)
        while let part = outer.next() {
            guard part != "..", let other = inner.next(), other == part else { return nil }
        }
        guard let first = inner.next() else { return (path.endIndex, true) }
        guard first != ".." else { return nil }
        while let part = inner.next() {
            guard part != ".." else { return nil }
        }
        return (first.startIndex, false)
    }

    private static func isAbsolute(_ path: String) -> Bool {
        path.unicodeScalars.first == "/"
    }

    /// The non-empty components of a path other than `.`, in order.
    private struct Components: IteratorProtocol {
        let text: Substring
        var index: String.Index

        init(_ path: String) {
            text = path[...]
            index = text.startIndex
        }

        mutating func next() -> Substring? {
            while index < text.endIndex {
                let end = text.unicodeScalars[index...].firstIndex(of: "/") ?? text.endIndex
                let part = text[index..<end]
                index = end < text.endIndex ? text.unicodeScalars.index(after: end) : end
                if !part.isEmpty, part != "." { return part }
            }
            return nil
        }
    }
}
