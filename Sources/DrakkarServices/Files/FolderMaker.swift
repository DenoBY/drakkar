import Foundation

/// Makes folders of Drakkar's own on disk.
package struct FolderMaker: Sendable {
    package init() {}

    /// Makes the folder `url` with what leads to it; one already there stays as it is.
    ///
    /// - Throws: The error of `FileManager`, such as when a file stands in the way.
    package func make(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
