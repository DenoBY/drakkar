#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One thing found in an automation's folder, as the listing reports it.
package struct AutomationFolderEntry: Sendable, Hashable {
    /// What the path is on disk.
    package enum Kind: Sendable, Hashable {
        /// A regular file, by its execute bit and the SHA-256 of its content in hex.
        case file(executable: Bool, digest: String)
        case symlink
        /// Neither a file nor a folder, such as a named pipe: it has no content to check.
        case special
    }

    /// The path from the folder's root, with `/` between names and no leading `/`.
    package var path: String
    package var kind: Kind

    package init(path: String, kind: Kind) {
        self.path = path
        self.kind = kind
    }
}

/// Why an automation's folder cannot run, in words for the person who owns it.
package struct AutomationFolderRefusal: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    /// The path that cannot stay in the folder.
    package var path: String
    package var description: String

    package init(path: String, description: String) {
        self.path = path
        self.description = description
    }
}

/// What the Allow of an automation covers: every file of its folder but `data/`.
package struct AutomationHashParts: Sendable, Hashable {
    /// The folder that scripts and the agent write to, which Allow does not check.
    package static let dataFolder = "data"

    /// One file Allow covers.
    package struct File: Sendable, Hashable {
        package var path: String
        package var executable: Bool
        package var digest: String
    }

    /// The files by path in byte order, so the same folder gives the same text whatever the listing's order.
    package let files: [File]

    /// Takes the folder's listing.
    ///
    /// - Parameter listing: Every file and link in the folder. Nothing below `data/` is checked, links too: a
    ///   script's virtual environment lives there, and permissions already stop the agent going through a link.
    ///   Finder writes `.DS_Store` by itself, so it neither runs nor waits for Allow.
    /// - Throws: `AutomationFolderRefusal` for the first link or special file by path.
    package init(listing: [AutomationFolderEntry]) throws(AutomationFolderRefusal) {
        let sorted = listing.sorted { Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8)) }
        var files: [File] = []
        for entry in sorted where !Self.isUnchecked(entry.path) {
            switch entry.kind {
            case .symlink:
                throw AutomationFolderRefusal(
                    path: entry.path,
                    description: "\(entry.path) is a symbolic link. An automation's folder can't hold links."
                )
            case .special:
                throw AutomationFolderRefusal(
                    path: entry.path,
                    description: "\(entry.path) is neither a file nor a folder, so it can't stay in the folder."
                )
            case .file(let executable, let digest):
                files.append(File(path: entry.path, executable: executable, digest: digest))
            }
        }
        self.files = files
    }

    private static func isUnchecked(_ path: String) -> Bool {
        PathKey.isStrictlyInside(path, dataFolder) || path == ".DS_Store" || path.hasSuffix("/.DS_Store")
    }

    /// The exact text the user allows; its SHA-256 is the folder's hash.
    ///
    /// Fields are length-prefixed, so text moved from one field to the next does not give the same result.
    package var approvalText: String {
        files
            .flatMap { [$0.path, $0.executable ? "executable" : "", $0.digest] }
            .map { "\($0.utf8.count):\($0)" }
            .joined(separator: "\n")
    }
}
