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

    func rollout(ofSession id: String) -> URL? { CodexRolloutIndex([sessions]).files(ofSession: id).last }

    /// The folder the session started in.
    func folder(ofSession id: String) -> String? {
        rollout(ofSession: id).flatMap(Self.firstItem)?["cwd"]?.stringValue
    }

    /// What Codex wrote of the session as it began `file`.
    static func firstItem(of file: URL) -> JSONValue? {
        guard let transcript = try? TranscriptFile(file) else { return nil }
        var line = Data()
        while line.count < firstLineLimit {
            guard let piece = try? transcript.read(at: UInt64(line.count), count: pieceBytes), !piece.isEmpty
            else {
                return nil
            }
            line.append(piece.prefix { $0 != UInt8(ascii: "\n") })
            guard piece.contains(UInt8(ascii: "\n")) else { continue }
            return (try? JSONDecoder().decode(JSONValue.self, from: line))?["payload"]
        }
        return nil
    }

    func lastPermissionProfile(ofSession id: String) -> String? {
        lastSettings(ofSession: id).flatMap(Self.permissionProfile)
    }

    static func permissionProfile(of settings: JSONValue) -> String? {
        settings["active_permission_profile"]?["id"]?.stringValue
    }

    /// What the session goes on with: its permissions among them.
    func lastSettings(ofSession id: String) -> JSONValue? {
        CodexRolloutIndex([sessions]).files(ofSession: id).reversed().lazy
            .compactMap { Self.lastSettings(ofSession: id, in: $0) }.first
    }

    private static func lastSettings(ofSession id: String, in file: URL) -> JSONValue? {
        guard var rest = try? Data(contentsOf: file, options: .mappedIfSafe)[...]
        else { return nil }
        var lastTurn: JSONValue?
        while !rest.isEmpty {
            let start = rest.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? rest.startIndex
            if let item = settingsItem(in: rest[start...]), let payload = item["payload"] {
                // As Codex picks them: a running turn may write down permissions already changed.
                if payload["thread_id"]?.stringValue == id { return payload["thread_settings"] }
                if lastTurn == nil, item["type"]?.stringValue == "turn_context" { lastTurn = payload }
            }
            rest = rest[..<start].dropLast()
        }
        return lastTurn
    }

    private static func settingsItem(in line: Data) -> JSONValue? {
        let beginning = line.prefix(lineKindLimit).lossyUTF8
        guard beginning.contains(#""turn_context""#) || beginning.contains(#""thread_settings_applied""#)
        else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: line)
    }
}
