import Foundation

/// The files of this Mac the window reads for itself: the paths a terminal's links name, and the files pasted on
/// the terminal of a server's session before they go up to it.
package protocol MacFiles: Sendable {
    /// The file or folder at `path`, as a standardized file URL; `nil` when nothing is there.
    func existing(atPath path: String) -> URL?

    /// Reads what is at `url`.
    ///
    /// - Parameters:
    ///   - url: The file or folder.
    ///   - followingLinks: Tells about the item a symbolic link leads to rather than the link.
    /// - Returns: The item.
    /// - Throws: The error of reading what is at `url`, such as nothing being there.
    func item(at url: URL, followingLinks: Bool) throws -> MacFileItem

    /// The bytes of the file at `url`.
    ///
    /// - Throws: The error of reading the file.
    func contents(of url: URL) throws -> Data
}

/// A file or folder on this Mac's disk, as ``MacFiles`` reads it.
package struct MacFileItem: Sendable, Hashable {
    /// Where the item is: the link's target when links were followed.
    package var url: URL
    package var isFolder: Bool
    /// True when the item is a file the user may run.
    package var isExecutable: Bool
    /// The size in bytes; 0 for a folder.
    package var size: Int
    /// The uniform type identifier of the item, such as `com.apple.application-bundle`; `nil` when macOS has none.
    package var typeIdentifier: String?

    /// Creates the item.
    package init(url: URL, isFolder: Bool, isExecutable: Bool, size: Int, typeIdentifier: String?) {
        self.url = url
        self.isFolder = isFolder
        self.isExecutable = isExecutable
        self.size = size
        self.typeIdentifier = typeIdentifier
    }
}
