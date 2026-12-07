import Foundation

/// Copies of videos on servers in this Mac's temporary folder, for the player, which plays only files: the store
/// holds the video's bytes, as the host has no reading in pieces.
package protocol VideoCopies: Sendable {
    /// Writes the bytes of a video to a new copy.
    ///
    /// - Parameters:
    ///   - data: The video's bytes.
    ///   - name: The file name, with its extension.
    /// - Returns: The copy, removed from disk once it is released.
    /// - Throws: The error of making the folder or writing the file.
    func copy(_ data: Data, name: String) async throws -> any VideoCopy
}

/// A copy of a server's video on this Mac's disk, removed once it is released.
package protocol VideoCopy: AnyObject, Sendable {
    /// The copy, under the file's own name: the player finds the format by its extension.
    var url: URL { get }
}
