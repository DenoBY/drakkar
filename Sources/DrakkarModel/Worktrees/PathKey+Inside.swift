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
        let found = withUTF8(path) { inner in
            withUTF8(folder) { outer in
                guard !inner.isEmpty, !outer.isEmpty, (inner[0] == slash) == (outer[0] == slash) else {
                    return Place.outside
                }
                return quickPlace(of: inner, in: outer) ?? place(of: inner, in: outer)
            }
        }
        switch found {
        case .outside: return nil
        case .folder: return (path.endIndex, true)
        case .inside(let offset): return (path.utf8.index(path.utf8.startIndex, offsetBy: offset), false)
        }
    }

    /// Where a path lies against a folder; inside, the byte offset of its first component past the folder.
    private enum Place {
        case outside
        case folder
        case inside(offset: Int)
    }

    static let slash = UInt8(ascii: "/")
    static let dot = UInt8(ascii: ".")

    /// Answers byte by byte for an absolute folder spelled plainly, without `.`, `..`, repeated or trailing
    /// slashes, as the hot callers keep theirs; `nil` when only ``place(of:in:)`` can tell.
    private static func quickPlace(
        of path: UnsafeBufferPointer<UInt8>,
        in folder: UnsafeBufferPointer<UInt8>
    ) -> Place? {
        guard folder[0] == slash else { return nil }
        var index = 0
        while index < folder.count {
            let byte = folder[index]
            if byte == slash, !isPlainStep(after: index, in: folder) { return nil }
            guard index < path.count else { return .outside }
            guard path[index] == byte else {
                guard byte < 0x80, path[index] < 0x80 else { return nil }
                return folder[index - 1] == slash && !isPlainStep(after: index - 1, in: path) ? nil : .outside
            }
            index += 1
        }
        guard index < path.count else { return .folder }
        guard path[index] == slash else { return path[index] < 0x80 ? .outside : nil }
        return quickPlace(past: index, in: path)
    }

    /// Answers for a path that went past its folder at the slash at `index`: inside when what follows has neither
    /// steps at its start nor a `..`; `nil` when only ``place(of:in:)`` can tell.
    private static func quickPlace(past index: Int, in path: UnsafeBufferPointer<UInt8>) -> Place? {
        let first = index + 1
        guard first < path.count, path[first] != slash, path[first] != dot else { return nil }
        var index = first
        while index < path.count {
            if path[index] == slash, isParentStep(after: index, in: path) { return nil }
            index += 1
        }
        return .inside(offset: first)
    }

    /// Returns true when the slash at `index` starts a component other than `.` and `..`.
    static func isPlainStep(after index: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        let next = index + 1
        guard next < bytes.count, bytes[next] != slash else { return false }
        guard bytes[next] == dot else { return true }
        let after = next + 1
        guard after < bytes.count, bytes[after] != slash else { return false }
        return bytes[after] != dot || (after + 1 < bytes.count && bytes[after + 1] != slash)
    }

    /// Returns true when the slash at `index` starts a `..` component.
    private static func isParentStep(after index: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        index + 2 < bytes.count && bytes[index + 1] == dot && bytes[index + 2] == dot
            && (index + 3 == bytes.count || bytes[index + 3] == slash)
    }

    private static func place(of path: UnsafeBufferPointer<UInt8>, in folder: UnsafeBufferPointer<UInt8>) -> Place {
        var outer = Components(folder)
        var inner = Components(path)
        while let part = outer.next() {
            guard !outer.isParent(part), let other = inner.next(), same(part, of: folder, other, of: path) else {
                return .outside
            }
        }
        guard let first = inner.next() else { return .folder }
        guard !inner.isParent(first) else { return .outside }
        while let part = inner.next() {
            guard !inner.isParent(part) else { return .outside }
        }
        return .inside(offset: first.lowerBound)
    }

    /// Compares two components by their bytes, and as text when either is not ASCII, as `String` does.
    private static func same(
        _ one: Range<Int>,
        of oneBytes: UnsafeBufferPointer<UInt8>,
        _ other: Range<Int>,
        of otherBytes: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        if one.count == other.count {
            var offset = 0
            while offset < one.count, oneBytes[one.lowerBound + offset] == otherBytes[other.lowerBound + offset] {
                offset += 1
            }
            if offset == one.count { return true }
        }
        guard !isASCII(one, of: oneBytes) || !isASCII(other, of: otherBytes) else { return false }
        return String(bytes: oneBytes[one], encoding: .utf8) == String(bytes: otherBytes[other], encoding: .utf8)
    }

    private static func isASCII(_ part: Range<Int>, of bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var index = part.lowerBound
        while index < part.upperBound, bytes[index] < 0x80 { index += 1 }
        return index == part.upperBound
    }

    static func withUTF8<Result>(_ text: String, _ body: (UnsafeBufferPointer<UInt8>) -> Result) -> Result {
        if let result = text.utf8.withContiguousStorageIfAvailable(body) { return result }
        var text = text
        return text.withUTF8(body)
    }

    /// The byte ranges of the non-empty components of a path other than `.`, in order.
    private struct Components: IteratorProtocol {
        let bytes: UnsafeBufferPointer<UInt8>
        var index = 0

        init(_ bytes: UnsafeBufferPointer<UInt8>) {
            self.bytes = bytes
        }

        mutating func next() -> Range<Int>? {
            while index < bytes.count {
                let start = index
                while index < bytes.count, bytes[index] != PathKey.slash { index += 1 }
                let part = start..<index
                if index < bytes.count { index += 1 }
                if !part.isEmpty, part.count != 1 || bytes[start] != PathKey.dot { return part }
            }
            return nil
        }

        /// Returns true when `part` is `..`.
        func isParent(_ part: Range<Int>) -> Bool {
            part.count == 2 && bytes[part.lowerBound] == PathKey.dot && bytes[part.lowerBound + 1] == PathKey.dot
        }
    }
}
