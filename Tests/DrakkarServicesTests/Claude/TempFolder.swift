import Foundation

/// A temporary folder at its real path, deleted with the object.
final class TempFolder: Sendable {
    let url: URL

    init() throws {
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
    func folder(_ path: String) throws -> URL {
        let folder = url.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Writes `text` to `path` inside, creating folders, and returns the file.
    @discardableResult
    func write(_ text: String, to path: String) throws -> URL {
        let file = url.appending(path: path, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }
}

/// Lines of Claude Code transcripts for tests.
enum TranscriptLines {
    static func user(_ uuid: String, _ text: String, cwd: String, at time: String = "2026-10-12T14:00:00.000Z")
        -> String
    {
        let record: [String: Any] = [
            "type": "user", "uuid": uuid, "timestamp": time, "cwd": cwd, "entrypoint": "cli", "gitBranch": "main",
            "message": ["role": "user", "content": text],
        ]
        return json(record)
    }

    static func assistant(_ uuid: String, parent: String, _ text: String, cwd: String) -> String {
        let record: [String: Any] = [
            "type": "assistant", "uuid": uuid, "parentUuid": parent, "timestamp": "2026-10-12T14:00:05.000Z",
            "cwd": cwd, "message": ["role": "assistant", "content": [["type": "text", "text": text]]],
        ]
        return json(record)
    }

    static func json(_ record: [String: Any]) -> String {
        // Fixtures are literals made of strings and dictionaries; serialization cannot fail.
        let data = (try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])) ?? Data()
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}
