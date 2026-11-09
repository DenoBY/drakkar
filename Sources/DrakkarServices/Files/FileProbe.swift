import DrakkarModel
import Foundation

/// Why a ``FileProbe`` could not tell what is at a path.
package enum FileProbeError: Error, Sendable, Hashable {
    /// The machine could not be asked, such as without a connection: what is there is not known.
    case unknown
}

/// Looks at a machine's file system for the stores, so tests can replace it.
package protocol FileProbe: Sendable {
    /// What is at `url`, links followed: `nil` when nothing is there.
    ///
    /// - Throws: ``FileProbeError/unknown`` when the machine cannot tell.
    func kind(of url: URL) async throws(FileProbeError) -> FileKind?

    /// The repositories on the first level of `folder`, by name; submodules and linked worktrees are not
    /// among them.
    func nestedRepositories(in folder: URL) async -> [URL]
}

extension FileProbe {
    /// True when a folder is at `url`; `nil` when the machine cannot tell.
    package func isFolder(_ url: URL) async -> Bool? {
        do {
            return try await kind(of: url) == .folder
        } catch {
            return nil
        }
    }
}

/// `FileProbe` of a machine, which its host answers on its own disk.
package struct HostFileProbe: FileProbe {
    private let findKind: @Sendable (URL) async throws -> FileKind?
    private let findRepositories: @Sendable (URL) async -> [URL]

    /// - Parameters:
    ///   - kind: What is at a path: the host's `files.kind`; it throws when the host cannot be asked.
    ///   - nestedRepositories: The repositories on the first level of a folder, in any order: the host's
    ///     `files.nestedRepositories`.
    package init(
        kind: @escaping @Sendable (URL) async throws -> FileKind?,
        nestedRepositories: @escaping @Sendable (URL) async -> [URL]
    ) {
        findKind = kind
        findRepositories = nestedRepositories
    }

    package func kind(of url: URL) async throws(FileProbeError) -> FileKind? {
        do {
            return try await findKind(url)
        } catch {
            throw .unknown
        }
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
