#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct CodexThread: Sendable, Hashable {
    /// Where the conversations people had come from; the threads of subagents and of Codex itself are left out.
    package static let listedSources = ["cli", "vscode", "exec", "appServer"]

    package let id: String
    package let folder: URL
    private let name: String?
    private let firstPrompt: String
    private let branch: String?
    private let startedAt: Date
    private let updatedAt: Date
    private let isHeadless: Bool
    private let file: URL?

    /// `nil` for a thread that is no conversation of the user's, or that has no prompt yet.
    package init?(_ value: JSONValue) {
        guard let id = value["id"]?.stringValue, UUID(uuidString: id) != nil,
            let folder = value["cwd"]?.stringValue,
            value["ephemeral"]?.boolValue != true, value["parentThreadId"]?.stringValue == nil,
            let prompt = value["preview"]?.stringValue, !prompt.isEmpty,
            let created = value["createdAt"]?.doubleValue
        else { return nil }
        self.id = id
        self.folder = URL(filePath: folder, directoryHint: .isDirectory)
        firstPrompt = prompt
        name = value["name"]?.stringValue.map(TranscriptText.singleLine).flatMap { $0.isEmpty ? nil : $0 }
        branch = value["gitInfo"]?["branch"]?.stringValue
        startedAt = Date(timeIntervalSince1970: created)
        updatedAt = Date(timeIntervalSince1970: value["updatedAt"]?.doubleValue ?? created)
        isHeadless = value["source"]?.stringValue == "exec"
        file = value["path"]?.stringValue.map { URL(filePath: $0, directoryHint: .notDirectory) }
    }

    package var summary: SessionSummary? {
        guard let file, Self.id(ofFile: file) == id else { return nil }
        let title = title
        return SessionSummary(
            id: id,
            agent: .codex,
            cwd: folder,
            title: title?.text ?? "(untitled)",
            titleSource: title?.source ?? .none,
            branch: branch,
            messageCount: nil,
            startedAt: startedAt,
            updatedAt: updatedAt,
            isHeadless: isHeadless,
            transcript: file
        )
    }

    /// Codex does not tell a name the user gave from its own.
    package var title: SessionTitle? {
        if let name { return SessionTitle(text: name, source: .generated) }
        return TranscriptText.promptLine(firstPrompt).map { SessionTitle(text: $0, source: .firstPrompt) }
    }

    package var lastActivity: Date { updatedAt }

    /// The conversation a file of Codex holds: `rollout-<time>-<id>.jsonl`.
    package static func id(ofFile file: URL) -> String? {
        let id = String(file.deletingPathExtension().lastPathComponent.suffix(36))
        return UUID(uuidString: id) == nil ? nil : id
    }
}
