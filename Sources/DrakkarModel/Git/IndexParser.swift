#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One entry of the index, as `git ls-files --stage -z` lists it.
package struct IndexEntry: Codable, Sendable, Hashable {
    /// File mode in octal: `100644`, `100755`, `120000` for a symbolic link.
    package var mode: String
    package var object: String
    /// 0 for a normal entry, 1–3 for the sides of a conflict.
    package var stage: Int
    package var path: String

    package init(mode: String, object: String, stage: Int, path: String) {
        self.mode = mode
        self.object = object
        self.stage = stage
        self.path = path
    }
}

extension GitParser {
    /// Arguments of `git ls-files` for ``indexEntries(_:)``, without paths.
    package static let indexEntryArguments = ["ls-files", "--stage", "-z"]

    /// Parses `git ls-files --stage -z`: `<mode> <object> <stage>\t<path>` per NUL-ended record.
    ///
    /// Records it does not understand are skipped.
    package static func indexEntries(_ text: String) -> [IndexEntry] {
        nulFields(text).compactMap { record in
            guard let tab = record.firstIndex(of: "\t") else { return nil }
            let fields = record[..<tab].split(separator: " ")
            guard fields.count == 3, let stage = Int(fields[2]) else { return nil }
            return IndexEntry(
                mode: String(fields[0]),
                object: String(fields[1]),
                stage: stage,
                path: String(record[record.index(after: tab)...])
            )
        }
    }
}
