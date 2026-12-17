extension PathKey {
    /// Folders a stream of paths is checked against: a path is looked up by its own parent folders, not compared
    /// with each folder, and is in a folder exactly when ``PathKey/isWithin(_:_:)`` says so.
    package struct Folders: Sendable, Hashable {
        /// The absolute folders without `.`, `..`, repeated or trailing slashes, by their spelling.
        private var plain: [Substring: String] = [:]
        /// The byte counts of `plain` when all of it is ASCII: no other count spells an ASCII path.
        private var counts: Set<Int>? = []
        /// Every folder, longest first.
        private var ordered: [String] = []
        /// The folders not in `plain`, longest first.
        private var others: [String] = []

        /// Creates the lookup over `folders`, spelled as given.
        package init(_ folders: some Sequence<String>) {
            for folder in folders {
                ordered.append(folder)
                switch PathKey.withUTF8(folder, PathKey.plainKind) {
                case nil:
                    others.append(folder)
                case .ascii:
                    plain[Substring(folder)] = folder
                    counts?.insert(folder.utf8.count)
                case .text:
                    plain[Substring(folder)] = folder
                    counts = nil
                }
            }
            ordered.sort { $0.count > $1.count }
            others.sort { $0.count > $1.count }
        }

        /// Returns the longest of the folders `path` is within, `nil` when none holds it.
        package func holding(_ path: String) -> String? {
            let lookup = PathKey.withUTF8(path) { bytes in
                PathKey.plainKind(bytes).map { kind in ancestor(of: path, bytes, filteringCounts: kind == .ascii) }
            }
            guard let found = lookup else { return ordered.first { PathKey.isWithin(path, $0) } }
            guard let other = others.first(where: { PathKey.isWithin(path, $0) }) else { return found }
            guard let found else { return other }
            return other.count > found.count ? other : found
        }

        /// Returns the longest of `plain` that is `path` or one of its parent folders.
        private func ancestor(of path: String, _ bytes: UnsafeBufferPointer<UInt8>, filteringCounts: Bool) -> String? {
            guard !plain.isEmpty else { return nil }
            let counts = filteringCounts ? counts : nil
            let utf8 = path.utf8
            var end = bytes.count
            while end > 1 {
                if end == bytes.count || bytes[end] == PathKey.slash, counts?.contains(end) != false,
                    let folder = plain[path[..<utf8.index(utf8.startIndex, offsetBy: end)]]
                {
                    return folder
                }
                end -= 1
            }
            return nil
        }
    }

    /// How a plain path, absolute and without `.`, `..`, repeated or trailing slashes, is spelled.
    enum PlainKind {
        case ascii
        /// Not all ASCII: it compares as text, and another byte count may spell it.
        case text
    }

    /// Returns how `bytes` spell a plain path, `nil` when they do not.
    static func plainKind(_ bytes: UnsafeBufferPointer<UInt8>) -> PlainKind? {
        guard bytes.count > 1, bytes[0] == slash else { return nil }
        var all: UInt8 = 0
        for index in bytes.indices {
            let byte = bytes[index]
            all |= byte
            if byte == slash, !isPlainStep(after: index, in: bytes) { return nil }
        }
        return all < 0x80 ? .ascii : .text
    }
}
