import DrakkarCore
import DrakkarServices
import DrakkarState
import Foundation
import os

/// `ClaudeProjectFinder` on the transcript folders of `~/.claude/projects`.
///
/// A folder name loses the path (`-Users-me-my-app` could be `my/app` or `my-app`), so the working
/// directory is read from the newest transcript of each folder instead.
nonisolated struct ClaudeProjectScanner: ClaudeProjectFinder {
    private static let log = Logger(subsystem: "dev.drakkar", category: "session")
    /// Transcripts tried per folder when the newest one has no working directory yet.
    private static let attempts = 3
    private static let worktreeMarkers = ["/.worktrees/", "/.claude/worktrees/"]

    let home: ClaudeHome

    @concurrent
    func projects() async -> [FoundProject] {
        let manager = FileManager.default
        let folders: [URL]
        do {
            folders = try manager.contentsOfDirectory(
                at: home.projects,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: .skipsHiddenFiles
            )
        } catch {
            // No ~/.claude/projects yet: Claude Code was never used here.
            let code = (error as NSError).code
            Self.log.info("No Claude Code projects: \(code, privacy: .public)")
            return []
        }
        var found: [String: FoundProject] = [:]
        for folder in folders {
            guard let project = Self.project(in: folder) else { continue }
            let key = project.folder.standardizedFileURL.path(percentEncoded: false)
            if let known = found[key], known.lastActivity >= project.lastActivity { continue }
            found[key] = project
        }
        return found.values.sorted { $0.lastActivity > $1.lastActivity }
    }

    private static func project(in folder: URL) -> FoundProject? {
        let transcripts = transcripts(in: folder)
        guard let newest = transcripts.first else { return nil }
        for (file, date) in transcripts.prefix(attempts) {
            guard let cwd = workingDirectory(of: file, modifiedAt: date) else { continue }
            // A workspace of a project, Drakkar's or Claude Code's own, is not a project to open.
            let path = cwd.path(percentEncoded: false)
            if worktreeMarkers.contains(where: path.contains) { return nil }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: cwd.path(percentEncoded: false), isDirectory: &isDirectory),
                isDirectory.boolValue
            else { return nil }
            return FoundProject(folder: cwd, sessions: transcripts.count, lastActivity: newest.1)
        }
        return nil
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
            return []
        }
        return files.filter { $0.pathExtension == "jsonl" }.compactMap { file in
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return date.map { (file, $0) }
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
