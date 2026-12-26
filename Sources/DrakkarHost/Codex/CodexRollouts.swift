import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CodexFolders {
    private static let firstLineLimit = 1 << 20
    private static let pieceBytes = 1 << 16
    private static let lineKindLimit = 200

    /// Codex names the file of a conversation `sessions/<year>/<month>/<day>/rollout-<time>-<id>.jsonl`.
    func rollout(ofSession id: String) -> URL? { Self.newest("-\(id).jsonl", in: sessions, depth: 3) }

    /// The folder the session started in.
    func folder(ofSession id: String) -> String? {
        guard let file = rollout(ofSession: id), let transcript = try? TranscriptFile(file) else { return nil }
        var line = Data()
        while line.count < Self.firstLineLimit {
            guard let piece = try? transcript.read(at: UInt64(line.count), count: Self.pieceBytes), !piece.isEmpty
            else {
                return nil
            }
            line.append(piece.prefix { $0 != UInt8(ascii: "\n") })
            guard piece.contains(UInt8(ascii: "\n")) else { continue }
            return (try? JSONDecoder().decode(JSONValue.self, from: line))?["payload"]?["cwd"]?.stringValue
        }
        return nil
    }

    func lastPermissionProfile(ofSession id: String) -> String? {
        guard let file = rollout(ofSession: id),
            var rest = try? Data(contentsOf: file, options: .mappedIfSafe)[...]
        else { return nil }
        func profile(_ settings: JSONValue?) -> String? {
            settings?["active_permission_profile"]?["id"]?.stringValue
        }
        var lastTurn: JSONValue?
        while !rest.isEmpty {
            let start = rest.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? rest.startIndex
            if let item = Self.settingsItem(in: rest[start...]), let payload = item["payload"] {
                // As Codex picks them: a running turn may write down permissions already changed.
                if payload["thread_id"]?.stringValue == id { return profile(payload["thread_settings"]) }
                if lastTurn == nil, item["type"]?.stringValue == "turn_context" { lastTurn = payload }
            }
            rest = rest[..<start].dropLast()
        }
        return profile(lastTurn)
    }

    private static func settingsItem(in line: Data) -> JSONValue? {
        let beginning = line.prefix(lineKindLimit).lossyUTF8
        guard beginning.contains(#""turn_context""#) || beginning.contains(#""thread_settings_applied""#)
        else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: line)
    }

    private static func newest(_ suffix: String, in folder: URL, depth: Int) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        guard depth > 0 else {
            return names.first { $0.hasSuffix(suffix) }.map { folder.appending(path: $0, directoryHint: .notDirectory) }
        }
        return names.sorted(by: >).lazy.compactMap {
            newest(suffix, in: folder.appending(path: $0, directoryHint: .isDirectory), depth: depth - 1)
        }.first
    }
}
