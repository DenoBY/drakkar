import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The folders Claude Code has worked in on the host, from the transcript folders of its `projects`.
///
/// A folder name loses the path (`-Users-me-my-app` could be `my/app` or `my-app`), so the working
/// directory is read from the newest transcripts of each folder instead.
package struct ClaudeProjects: Sendable {
    /// Transcripts tried per folder when the newest ones have no working directory yet.
    static let attempts = 3
    /// Workspaces of a project, Drakkar's or Claude Code's own, are not projects to open.
    private static let worktreeMarkers = ["/.worktrees/", "/.claude/worktrees/"]

    private let home: ClaudeFolders

    /// Reads the projects of Claude Code's folder `home`.
    package init(home: ClaudeFolders) {
        self.home = home
    }

    /// Folders that still exist, most recently active first.
    ///
    /// - Parameter worktreesRoot: The configured root of workspaces; copies under it are not projects either.
    /// - Returns: The projects, most recently active first.
    @concurrent
    package func projects(worktreesRoot: URL?) async -> [AgentProject] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: home.projects.path(percentEncoded: false))
        } catch {
            // No projects folder yet: Claude Code was never used here.
            return []
        }
        let root = worktreesRoot.map(Self.spellings(of:)) ?? []
        // Two transcript folders can name the same directory (a symlinked path, an old name).
        var found: [String: AgentProject] = [:]
        for name in names where !name.hasPrefix(".") {
            let folder = home.projects.appending(path: name, directoryHint: .isDirectory)
            guard let project = Self.project(in: folder, worktreesRoot: root) else { continue }
            let key = project.folder.standardizedFileURL.path(percentEncoded: false)
            if let known = found[key] {
                found[key] = AgentProject(
                    folder: known.folder,
                    sessions: known.sessions + project.sessions,
                    lastActivity: max(known.lastActivity, project.lastActivity)
                )
            } else {
                found[key] = project
            }
        }
        return found.values.sorted { $0.lastActivity > $1.lastActivity }
    }

    private static func project(in folder: URL, worktreesRoot: [String]) -> AgentProject? {
        let transcripts = ClaudeSessions.transcripts(in: folder)
            .filter { !$0.url.lastPathComponent.hasPrefix(".") }
            .sorted { $0.modified > $1.modified }
        guard let newest = transcripts.first else { return nil }
        for stamp in transcripts.prefix(attempts) {
            guard let cwd = workingDirectory(of: stamp) else { continue }
            let path = cwd.path(percentEncoded: false)
            if worktreeMarkers.contains(where: path.contains) || worktreesRoot.contains(where: path.hasPrefix) {
                return nil
            }
            var info = stat()
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            return AgentProject(folder: cwd, sessions: transcripts.count, lastActivity: newest.modified)
        }
        return nil
    }

    /// The path of `root` as given and resolved, each with a trailing slash: what a path inside it starts with.
    private static func spellings(of root: URL) -> [String] {
        let spellings = [ClaudeFolders.plainPath(of: root), ClaudeFolders.realPath(of: root)]
        return Array(Set(spellings.map { $0.hasSuffix("/") ? $0 : $0 + "/" }))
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
