#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a moved workspace must hold on the machine it moves to, as read on the machine it leaves: the
/// commit, what git tells of the index and the working copy, and the bytes of every file that is not the commit's.
package struct MoveFingerprint: Codable, Hashable, Sendable {
    /// The commit checked out.
    package var head: String
    /// The branch checked out.
    package var branch: String
    /// The entries of `git status --porcelain=v2` but the ignored, sorted: the index's object names and modes of
    /// every changed path, and every untracked one.
    package var status: [String]
    /// Each file of the working copy that is not the commit's, by its path in the workspace: changed, new, and the
    /// Copy files git ignores; its kind and the SHA-256 of its bytes, of its target for a link.
    package var files: [String: String]

    package init(head: String, branch: String, status: [String], files: [String: String]) {
        self.head = head
        self.branch = branch
        self.status = status
        self.files = files
    }

    /// What the file at `path` is: `x` for an executable file, `f` for any other, `l` for a link; and the
    /// SHA-256 of its bytes.
    package static func entry(executable: Bool, link: Bool, sha256: String) -> String {
        "\(link ? "l" : executable ? "x" : "f") \(sha256)"
    }

    /// The paths, or `HEAD` and `branch`, where `other` differs from this one, sorted.
    package func differences(from other: MoveFingerprint) -> [String] {
        var differ: Set<String> = []
        if head != other.head { differ.insert("HEAD") }
        if branch != other.branch { differ.insert("branch") }
        for line in Set(status).symmetricDifference(other.status) {
            differ.insert(Self.path(ofStatus: line))
        }
        for path in Set(files.keys).union(other.files.keys) where files[path] != other.files[path] {
            differ.insert(path)
        }
        return differ.sorted()
    }

    /// The path a `--porcelain=v2` entry names: its last field, the new one of a rename.
    package static func path(ofStatus line: String) -> String {
        let fields = line.split(separator: " ", omittingEmptySubsequences: false)
        switch fields.first {
        case "1": return fields.dropFirst(8).joined(separator: " ")
        case "2": return fields.dropFirst(9).joined(separator: " ").split(separator: "\t").first.map(String.init) ?? line
        case "u": return fields.dropFirst(10).joined(separator: " ")
        case "?", "!": return fields.dropFirst().joined(separator: " ")
        default: return line
        }
    }
}

/// The note the agent of a moved workspace reads with the user's first message on the machine it moved to: its
/// conversation still names the old paths.
package enum MoveNote {
    /// The note's text.
    ///
    /// - Parameters:
    ///   - from: The machine the workspace left, as the user names it.
    ///   - to: The machine it moved to.
    ///   - path: Where the workspace is now.
    ///   - oldPath: Where it was.
    ///   - oldHome: The home folder of the machine it left.
    /// - Returns: The note, in the agent's terms.
    package static func text(from: String, to: String, path: String, oldPath: String, oldHome: String) -> String {
        "This workspace moved from \(from) to \(to). The project is now at \(path) (was \(oldPath)); \(oldPath) and "
            + "\(oldHome) don't exist here. Re-read files before editing."
    }
}
