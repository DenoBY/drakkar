import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The folders Claude Code has worked in on the host, from the transcript folders of its `projects`.
///
/// A folder name loses the path (`-Users-me-my-app` could be `my/app` or `my-app`), so the working
/// directory is read from the newest transcripts of each folder instead.
package struct ClaudeProjects: Sendable {
    /// Transcripts tried per folder when the newest ones have no working directory yet.
    static let attempts = 3

    private let home: ClaudeFolders

    /// Reads the projects of Claude Code's folder `home`.
    package init(home: ClaudeFolders) {
        self.home = home
    }

    /// The working directory of each transcript folder; two can name the same one (a symlinked path, an old name).
    @concurrent
    package func folders() async -> [AgentProject] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: home.projects.path(percentEncoded: false))
        } catch {
            // No projects folder yet: Claude Code was never used here.
            return []
        }
        return names.filter { !$0.hasPrefix(".") }.compactMap {
            Self.project(in: home.projects.appending(path: $0, directoryHint: .isDirectory))
        }
    }

    private static func project(in folder: URL) -> AgentProject? {
        let transcripts = ClaudeSessions.transcripts(in: folder)
            .filter { !$0.url.lastPathComponent.hasPrefix(".") }
            .sorted { $0.modified > $1.modified }
        guard let newest = transcripts.first,
            let cwd = transcripts.prefix(attempts).lazy.compactMap(workingDirectory(of:)).first
        else { return nil }
        return AgentProject(folder: cwd, agent: .claude, sessions: transcripts.count, lastActivity: newest.modified)
    }

    private static func workingDirectory(of stamp: ClaudeSessions.FileStamp) -> URL? {
        let head: Data
        do {
            let file = try TranscriptFile(stamp.url)
            head = try file.read(at: 0, count: SessionSummaryReader.headBytes)
        } catch {
            return nil
        }
        let whole = head.count < SessionSummaryReader.headBytes
        return SessionSummaryReader.summary(
            head: head,
            tail: whole ? nil : Data(),
            messageCount: 0,
            transcript: stamp.url,
            modifiedAt: stamp.modified
        )?.cwd
    }
}
