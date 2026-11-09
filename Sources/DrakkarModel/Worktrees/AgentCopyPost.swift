#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An agent's copy the agent's `worktree-create` hook just made or reused, posted to its host's `/copy` for the
/// synced and copied files of the workspace it was made from: `{"copy": "<absolute path>", "reused": true}`.
package struct AgentCopyPost: Sendable, Hashable {
    /// How long the files may take: then the copy stops, goes without the rest, and the hook gets 202 before its
    /// curl gives up (the links come first, so the hook links nothing itself).
    package static let deadline: Duration = .seconds(300)

    /// The copy, an absolute path from the body; nothing has checked yet that it is one.
    package var copy: URL
    /// True when the hook reused a copy it made before: it gets the links, not the copied files again.
    package var reused: Bool

    package init(copy: URL, reused: Bool = false) {
        self.copy = copy
        self.reused = reused
    }

    /// Reads a `/copy` body, `reused` false when left out; `nil` for anything else, a relative path among it.
    package init?(json body: some Sequence<UInt8>) {
        guard let decoded = try? JSONDecoder().decode(Body.self, from: Data(body)),
            decoded.copy.hasPrefix("/"), !decoded.copy.contains("\0")
        else { return nil }
        self.init(copy: URL(filePath: decoded.copy, directoryHint: .isDirectory), reused: decoded.reused ?? false)
    }

    private struct Body: Decodable {
        let copy: String
        let reused: Bool?
    }
}
