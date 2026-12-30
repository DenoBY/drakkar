import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Named only by lines of the first message: so they go wherever its text goes, through a setup that waits, another try
/// and another run of Drakkar.
package struct FirstFiles: Sendable {
    /// No session of a server can have this name: its folder would go with the session.
    private static let folderName = "first_files"

    package let folder: URL

    package init(inPastes pastes: URL) {
        folder = pastes.appending(path: Self.folderName, directoryHint: .isDirectory)
    }

    package static func text(_ text: String?, naming paths: [String]) -> String {
        ([text ?? ""] + paths).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Anyone may have written the text: a line counts only as the very path of a file Drakkar put here.
    package func named(in text: String) -> [String] {
        guard let root = PathKey.realIfPresent(folder) else { return [] }
        return text.split(separator: "\n").map(String.init).filter { line in
            let parts = line.utf8.dropFirst(root.utf8.count + 1).split(separator: UInt8(ascii: "/"), maxSplits: 2)
            guard line.utf8.starts(with: "\(root)/".utf8), parts.count == 2,
                UUID(uuidString: String(Substring(parts[0]))) != nil,
                PathKey.realIfPresent(line).map({ $0.utf8.elementsEqual(line.utf8) }) == true
            else { return false }
            var status = stat()
            return lstat(line, &status) == 0 && status.st_mode & S_IFMT == S_IFREG
        }
    }
}
