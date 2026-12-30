#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Named only by lines of the first message: so they go wherever its text goes, through a setup that waits, another try
/// and another run of Drakkar.
package enum FirstFiles {
    /// No session of a server can have this name: its folder would go with the session.
    package static let folderName = "first_files"

    package static func text(_ text: String?, naming paths: [String]) -> String {
        ([text ?? ""] + paths).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    package static func paths(in text: String) -> [String] {
        text.split(separator: "\n").filter { line in
            let parts = line.split(separator: "/", omittingEmptySubsequences: false)
            return parts.count > 4 && parts[0].isEmpty && !parts.contains("..")
                && parts[parts.count - 3] == folderName && UUID(uuidString: String(parts[parts.count - 2])) != nil
        }
        .map(String.init)
    }
}
