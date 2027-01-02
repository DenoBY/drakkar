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

    static func lastFolder(ofSession id: String, in file: URL) -> String? {
        (lastSettings(ofSession: id, in: file)?["cwd"] ?? firstItem(of: file)?["cwd"])?.stringValue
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
        var lastTurn: JSONValue?
        var settings: JSONValue?
        readBackwards(file, kinds: ["turn_context", "thread_settings_applied"]) { item in
            guard let payload = item["payload"] else { return true }
            // As Codex picks them: a running turn may write down permissions already changed.
            if payload["thread_id"]?.stringValue == id {
                settings = payload["thread_settings"]
                return false
            }
            if lastTurn == nil, item["type"]?.stringValue == "turn_context" { lastTurn = payload }
            return true
        }
        return settings ?? lastTurn
    }

    static func context(in file: URL) -> CodexContext {
        var context = CodexContext()
        readBackwards(file, kinds: ["token_count", "task_started"]) { item in
            context.fillGaps(from: item)
            return context.usedTokens == nil || context.windowSize == nil
        }
        return context
    }

    private static func readBackwards(_ file: URL, kinds: [String], whileTrue take: (JSONValue) -> Bool) {
        guard var rest = try? Data(contentsOf: file, options: .mappedIfSafe)[...] else { return }
        let names = kinds.map { "\"\($0)\"" }
        while !rest.isEmpty {
            let start = rest.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? rest.startIndex
            let line = rest[start...]
            let beginning = line.prefix(lineKindLimit).lossyUTF8
            if names.contains(where: beginning.contains),
                let item = try? JSONDecoder().decode(JSONValue.self, from: line), !take(item)
            {
                return
            }
            rest = rest[..<start].dropLast()
        }
    }
}
