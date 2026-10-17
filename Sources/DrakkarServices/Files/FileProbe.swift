import Foundation

/// What is at a path on disk.
package enum FileKind: Sendable, Hashable {
    case file
    case folder
}

/// Looks at the file system for the stores, so tests can replace it.
package protocol FileProbe: Sendable {
    /// What is at `url`, `nil` when nothing is there.
    func kind(of url: URL) -> FileKind?
}

/// `FileProbe` on `FileManager`.
package struct SystemFileProbe: FileProbe {
    package init() {}

    package func kind(of url: URL) -> FileKind? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
            return nil
        }
        return isDirectory.boolValue ? .folder : .file
    }
}
