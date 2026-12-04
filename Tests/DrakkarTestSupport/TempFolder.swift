import Foundation

/// A temporary folder at its real path, deleted with the object.
package final class TempFolder: Sendable {
    package let url: URL

    package init() throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // Claude Code names project folders after real paths: /private/var, not /var.
        let real = realpath(base.path(percentEncoded: false), nil).map { path in
            defer { free(path) }
            return String(cString: path)
        }
        url = URL(filePath: real ?? base.path(percentEncoded: false), directoryHint: .isDirectory)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    /// Creates the folder `path` inside and returns it.
    package func folder(_ path: String) throws -> URL {
        let folder = url.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Writes `text` to `path` inside, creating folders, and returns the file.
    @discardableResult
    package func write(_ text: String, to path: String) throws -> URL {
        let file = url.appending(path: path, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    /// Writes `text` to `path` inside as a program the tests run, creating folders, and returns the file.
    @discardableResult
    package func writeProgram(_ text: String, to path: String) throws -> URL {
        let file = url.appending(path: path, directoryHint: .notDirectory)
        try ProcessStarts.writeProgram(text, to: file)
        return file
    }
}
