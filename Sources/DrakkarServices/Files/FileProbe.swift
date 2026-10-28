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

    /// The repositories on the first level of `folder`, by name; submodules and linked worktrees are not
    /// among them (``NestedRepositories/firstLevel(in:)``).
    func nestedRepositories(in folder: URL) async -> [URL]
}

extension FileProbe {
    /// Reads the disk, which fakes of ``kind(of:)`` leave alone: their made-up folders hold nothing.
    @concurrent
    package func nestedRepositories(in folder: URL) async -> [URL] {
        NestedRepositories.firstLevel(in: folder)
    }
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
