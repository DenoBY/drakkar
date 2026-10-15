import DrakkarCore
import Foundation
import os

/// A folder Claude Code has worked in, from its transcripts in `~/.claude/projects`.
package struct ClaudeProject: Sendable, Hashable {
    /// The working directory of the sessions.
    package var folder: URL
    /// Number of session transcripts.
    package var sessions: Int
    /// When the newest transcript was last written.
    package var lastActivity: Date

    package init(folder: URL, sessions: Int, lastActivity: Date) {
        self.folder = folder
        self.sessions = sessions
        self.lastActivity = lastActivity
    }
}

/// Lists the folders Claude Code has worked in.
package protocol ClaudeProjectFinder: Sendable {
    /// Folders that still exist on disk, most recently active first.
    func projects() async -> [ClaudeProject]
}

/// `ClaudeProjectFinder` on the transcript folders of `~/.claude/projects`.
///
/// A folder name loses the path (`-Users-me-my-app` could be `my/app` or `my-app`), so the working
/// directory is read from the newest transcripts of each folder instead.
package struct ClaudeProjectScanner: ClaudeProjectFinder {
    private static let log = Logger(subsystem: "dev.drakkar", category: "session")
    /// Transcripts tried per folder when the newest ones have no working directory yet.
    static let attempts = 3
    /// Workspaces of a project, Drakkar's or Claude Code's own, are not projects to open.
    private static let worktreeMarkers = ["/.worktrees/", "/.claude/worktrees/"]

    private let home: ClaudeHome
    /// The configured workspace root; copies under it are not projects either.
    private let worktreesRoot: @Sendable () async -> URL?

    /// - Parameters:
    ///   - home: Where Claude Code keeps its files.
    ///   - worktreesRoot: Reads the workspace root setting; asked at every scan, as the setting changes.
    package init(home: ClaudeHome, worktreesRoot: @escaping @Sendable () async -> URL? = { nil }) {
        self.home = home
        self.worktreesRoot = worktreesRoot
    }

    @concurrent
    package func projects() async -> [ClaudeProject] {
        let folders: [URL]
        do {
            folders = try FileManager.default.contentsOfDirectory(
                at: home.projects,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            )
        } catch {
            // No ~/.claude/projects yet: Claude Code was never used here.
            Self.log.info("No Claude Code projects: \(ErrorKind.of(error), privacy: .public)")
            return []
        }
        let root = await worktreesRoot()
        // Two transcript folders can name the same directory (a symlinked path, an old name).
        var found: [String: ClaudeProject] = [:]
        for folder in folders {
            guard let project = Self.project(in: folder, worktreesRoot: root) else { continue }
            let key = project.folder.standardizedFileURL.path(percentEncoded: false)
            if let known = found[key] {
                found[key] = ClaudeProject(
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

    private static func project(in folder: URL, worktreesRoot: URL?) -> ClaudeProject? {
        let transcripts = transcripts(in: folder)
        guard let newest = transcripts.first else { return nil }
        for (file, date) in transcripts.prefix(attempts) {
            guard let cwd = workingDirectory(of: file, modifiedAt: date) else { continue }
            let path = cwd.path(percentEncoded: false)
            if worktreeMarkers.contains(where: path.contains) || isUnder(worktreesRoot, path) { return nil }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return nil
            }
            return ClaudeProject(folder: cwd, sessions: transcripts.count, lastActivity: newest.1)
        }
        return nil
    }

    private static func isUnder(_ root: URL?, _ path: String) -> Bool {
        guard let root else { return false }
        let spellings = [root.path(percentEncoded: false), root.resolvingSymlinksInPath().path(percentEncoded: false)]
        return spellings.contains { path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }

    /// The `.jsonl` files of a folder with their modification dates, newest first.
    private static func transcripts(in folder: URL) -> [(URL, Date)] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: .skipsHiddenFiles
            )
        } catch {
            // A stray file next to the project folders, or one that went away while listing.
            return []
        }
        return files.filter { $0.pathExtension == "jsonl" }
            .compactMap { file in
                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
                return values?.contentModificationDate.map { (file, $0) }
            }
            .sorted { $0.1 > $1.1 }
    }

    private static func workingDirectory(of file: URL, modifiedAt date: Date) -> URL? {
        let head: Data
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            head = try handle.read(upToCount: SessionSummaryReader.headBytes) ?? Data()
        } catch {
            return nil
        }
        let whole = head.count < SessionSummaryReader.headBytes
        return SessionSummaryReader.summary(
            head: head,
            tail: whole ? nil : Data(),
            messageCount: 0,
            transcript: file,
            modifiedAt: date
        )?.cwd
    }
}
