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
    /// among them.
    func nestedRepositories(in folder: URL) async -> [URL]
}

/// `FileProbe` on `FileManager`, with the repositories in a folder found by the machine's host.
package struct SystemFileProbe: FileProbe {
    private let findRepositories: @Sendable (URL) async -> [URL]

    /// - Parameter nestedRepositories: The repositories on the first level of a folder, in any order: the host's
    ///   `files.nestedRepositories`.
    package init(nestedRepositories: @escaping @Sendable (URL) async -> [URL]) {
        findRepositories = nestedRepositories
    }

    package func kind(of url: URL) -> FileKind? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
            return nil
        }
        return isDirectory.boolValue ? .folder : .file
    }

    package func nestedRepositories(in folder: URL) async -> [URL] {
        Self.byName(await findRepositories(folder))
    }

    /// `repositories` by name, as Finder orders them.
    package static func byName(_ repositories: [URL]) -> [URL] {
        repositories.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }
}
