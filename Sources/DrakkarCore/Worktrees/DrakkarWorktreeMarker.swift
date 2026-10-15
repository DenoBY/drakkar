import Foundation

/// The note Drakkar leaves in a workspace's gitdir (`.git/worktrees/<id>/drakkar.json`).
///
/// It lives in the gitdir, not the checkout, so agents and `git status` never see it, and it
/// survives the folder moving or going missing.
package struct DrakkarWorktreeMarker: Sendable, Hashable, Codable {
    package var version: Int
    package var id: UUID
    /// Absolute path of the main checkout of the project the workspace belongs to.
    package var projectRoot: String
    package var name: String
    package var branch: String
    /// The ref the branch was made from; Review and the PR compare against it.
    package var base: String
    /// Absolute path of the worktree this one was made from, when it is not the main checkout.
    package var parent: String?
    /// Shared by the worktrees of one linked workspace across repositories.
    package var linkID: UUID?

    /// The marker format this version of Drakkar writes.
    package static let currentVersion = 1
    /// Name of the marker file inside the gitdir.
    package static let fileName = "drakkar.json"

    package init(
        version: Int = currentVersion,
        id: UUID,
        projectRoot: String,
        name: String,
        branch: String,
        base: String,
        parent: String? = nil,
        linkID: UUID? = nil
    ) {
        self.version = version
        self.id = id
        self.projectRoot = projectRoot
        self.name = name
        self.branch = branch
        self.base = base
        self.parent = parent
        self.linkID = linkID
    }

    /// Decodes a marker; `nil` when the data is not one.
    package static func decode(_ data: Data) -> DrakkarWorktreeMarker? {
        // A marker another version wrote badly only costs the workspace its kind, not the list.
        try? JSONDecoder().decode(DrakkarWorktreeMarker.self, from: data)
    }

    /// Encodes the marker with sorted keys, so rewriting an unchanged marker changes no bytes.
    ///
    /// - Throws: `EncodingError` from `JSONEncoder`.
    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
