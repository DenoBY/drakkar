import Foundation

/// Reads the start of a file, for showing files git does not track yet.
package protocol FileReader: Sendable {
    /// Returns at most `limit` bytes of `file`, `nil` when it cannot be read.
    func read(_ file: URL, limit: Int) async -> Data?
}

/// `FileReader` on `FileHandle`, off the caller's actor; it also reads whole files for the
/// composition root.
package struct SystemFileReader: FileReader {
    package init() {}

    @concurrent
    package func read(_ file: URL, limit: Int) async -> Data? {
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            return try handle.read(upToCount: limit) ?? Data()
        } catch {
            // A missing or unreadable file shows as one without text; the caller says so.
            return nil
        }
    }

    /// Returns the whole of `file`, `nil` when there is none.
    ///
    /// - Throws: The read error of a file that is there but cannot be read.
    @concurrent
    package func contents(of file: URL) async throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return nil }
        return try Data(contentsOf: file)
    }
}
