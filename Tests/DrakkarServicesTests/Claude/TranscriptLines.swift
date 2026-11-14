import Foundation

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
