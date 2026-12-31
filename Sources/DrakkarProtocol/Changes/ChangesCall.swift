import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `changes.*` group: a folder's changes as Review opens it, compared with what the host finds itself.
///
/// A `path` is one ``ChangeList/files`` has: the host looks it up in the list it reads anew.
package enum ChangesCall: Codable, Hashable, Sendable {
    /// ``ChangeSummary``, on a stream.
    case summary(address: WorkspaceAddress)
    /// ``ChangeList``, on a stream.
    case list(address: WorkspaceAddress)
    /// ``ChangedFileDiff``, on a stream.
    case diff(address: WorkspaceAddress, path: String)
    /// ``ChangedFileContent``, on a stream.
    case content(address: WorkspaceAddress, path: String)

    package var method: String {
        switch self {
        case .summary: "changes.summary"
        case .list: "changes.list"
        case .diff: "changes.diff"
        case .content: "changes.content"
        }
    }

    package var changesState: Bool { false }
}

extension ChangesCall: NamedCall {}

package struct ChangeSummary: Codable, Hashable, Sendable {
    package var files: Int
    package var added: Int
    package var removed: Int

    package init(files: Int, added: Int, removed: Int) {
        self.files = files
        self.added = added
        self.removed = removed
    }

    /// Leaves out the files git does not track, as the counts of the sidebar and of Review do.
    package init(of files: [FileChange]) {
        let tracked = files.filter { $0.kind != .untracked }
        self.init(
            files: tracked.count,
            added: tracked.reduce(0) { $0 + ($1.additions ?? 0) },
            removed: tracked.reduce(0) { $0 + ($1.deletions ?? 0) }
        )
    }
}

package struct ChangeList: Codable, Hashable, Sendable {
    /// One, or each repository of a folder of several; none for a folder without git.
    package var repositories: [ChangedRepository]
    /// A binary file and a new one too large to read have no counts.
    package var files: [FileChange]
    /// Of all the files, those left out of ``files`` too.
    package var summary: ChangeSummary
    package var isCut: Bool

    package init(repositories: [ChangedRepository], files: [FileChange], summary: ChangeSummary, isCut: Bool) {
        self.repositories = repositories
        self.files = files
        self.summary = summary
        self.isCut = isCut
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repositories = try container.decodeEach(ChangedRepository.self, forKey: .repositories)
        files = try container.decodeEach(FileChange.self, forKey: .files)
        summary = try container.decode(ChangeSummary.self, forKey: .summary)
        isCut = try container.decode(Bool.self, forKey: .isCut)
    }
}

package struct ChangedRepository: Codable, Hashable, Sendable {
    package var name: String
    /// What the paths of its files begin with, `web/`; empty for the folder's own repository.
    package var prefix: String
    package var branch: String?
    /// The branch its files are compared with from where they parted; `nil` for what is not committed.
    package var comparedWith: String?

    package init(name: String, prefix: String, branch: String?, comparedWith: String?) {
        self.name = name
        self.prefix = prefix
        self.branch = branch
        self.comparedWith = comparedWith
    }
}

package struct ChangedFileDiff: Codable, Hashable, Sendable {
    package var diff: FileDiff
    /// The file as it is now, to color the excerpts by; `nil` when it is new and the diff has it whole, gone or too
    /// large.
    package var newFileLines: [String]?
    package var isCut: Bool

    package init(diff: FileDiff, newFileLines: [String]?, isCut: Bool) {
        self.diff = diff
        self.newFileLines = newFileLines
        self.isCut = isCut
    }
}

package struct ChangedFileContent: Codable, Hashable, Sendable {
    package struct Kind: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        package static let file = Kind(rawValue: "file")
        /// ``ChangedFileContent/data`` is where the link leads, as git keeps one: the host never follows it.
        package static let link = Kind(rawValue: "link")
        /// A submodule, a folder or a device: it has no data.
        package static let notAFile = Kind(rawValue: "notAFile")
        package static let missing = Kind(rawValue: "missing")
    }

    package var kind: Kind
    package var data: Data?

    package init(kind: Kind, data: Data? = nil) {
        self.kind = kind
        self.data = data
    }
}

/// What a device's connection takes in one answer.
package enum ChangeLimits {
    package static let mostFiles = 2000
    package static let mostDiffBytes = 512 * 1024
    package static let largestDiffedFile = 8 << 20
    package static let largestContent = 4 << 20
}
