#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How much a commit's tree holds, as `git ls-tree -r -l -z` lists it.
package struct GitTreeSize: Codable, Sendable, Hashable {
    /// Entries: files, links and submodules.
    package var files: Int
    /// Bytes of the files; a submodule adds none.
    package var bytes: Int

    package init(files: Int, bytes: Int) {
        self.files = files
        self.bytes = bytes
    }

    /// Counts one `ls-tree -l` record, without its NUL: an entry, and its size when it has one.
    package mutating func add(record: Data) {
        files += 1
        let header = record.prefix { $0 != UInt8(ascii: "\t") }
        let parts = (String(bytes: header, encoding: .utf8) ?? "").split(whereSeparator: \.isWhitespace)
        if parts.count == 4, let size = Int(parts[3]) { bytes += size }
    }

    /// Whether it holds more than `limit` does, in entries or in bytes.
    package func exceeds(_ limit: GitTreeSize) -> Bool {
        files > limit.files || bytes > limit.bytes
    }
}

extension GitParser {
    /// Arguments to pass to git for `treeSize(_:)`.
    package static let treeSizeArguments = ["ls-tree", "-r", "-l", "-z", "HEAD"]

    /// Parses `git ls-tree -r -l -z`: `<mode> <type> <object> <size>\t<path>` records, NUL-separated.
    ///
    /// - Parameter output: The text git printed.
    /// - Returns: The entries and their bytes; a record it does not understand counts as an entry.
    package static func treeSize(_ output: String) -> GitTreeSize {
        var size = GitTreeSize(files: 0, bytes: 0)
        for record in nulFields(output) where !record.isEmpty {
            size.add(record: Data(record.utf8))
        }
        return size
    }
}

extension GitParser {
    /// Parses `git ls-tree -z`: the paths of the `<mode> <type> <object>\t<path>` records whose mode is a
    /// symbolic link's, `120000`; a record it does not understand is skipped.
    ///
    /// - Parameter output: The text git printed.
    /// - Returns: The paths of the links.
    package static func symbolicLinks(_ output: String) -> Set<String> {
        Set(
            nulFields(output).compactMap { record in
                guard record.hasPrefix("120000 "), let tab = record.firstIndex(of: "\t") else { return nil }
                let path = record[record.index(after: tab)...]
                return path.isEmpty ? nil : String(path)
            }
        )
    }
}
