import DrakkarLocalFiles
import DrakkarModel
import Foundation

extension FileFlowStore {
    package func history(of id: String, in flow: String) -> [FlowLineVersion] {
        versions(in: historyFolder(flow: flow, line: id))
    }

    package func history(ofFile path: String, line id: String, in flow: String) -> [FlowLineVersion] {
        guard FlowSkillFolder.isSafe(path) else { return [] }
        return versions(in: fileHistoryFolder(flow: flow, line: id, path: path))
    }

    /// The versions in the history folder `folder` that read as text, newest first.
    private func versions(in folder: URL) -> [FlowLineVersion] {
        let authors = FlowVersionAuthors.read(in: folder)
        return historyFiles(in: folder).reversed().compactMap { file in
            guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            let stamp = Self.stamp(of: file)
            return FlowLineVersion(
                stamp: stamp,
                text: text,
                changedBy: authors.versions[stamp].flatMap(FlowVersionAuthor.init(mark:))
            )
        }
    }

    /// Moves the history of the file `old` of skill `line` to `new`, unless `new` has one already.
    func moveFileHistory(of line: String, in flow: String, from old: String, to new: String) {
        let source = fileHistoryFolder(flow: flow, line: line, path: old)
        let target = fileHistoryFolder(flow: flow, line: line, path: new)
        guard FilePaths.isFolder(source), !FileManager.default.fileExists(atPath: PathKey.plain(target)) else {
            return
        }
        try? FileManager.default.moveItem(atPath: PathKey.plain(source), toPath: PathKey.plain(target))
    }

    /// Keeps the text of every line file of `folder` and the `SKILL.md` of every skill folder in it
    /// as a version in the history of `flow`, by id; nothing is moved.
    func keepVersionsInHistory(in folder: URL, flow: String) throws(FlowStoreError) {
        for file in visibleItems(in: folder) where file.pathExtension == FlowFile.lineExtension {
            guard !FilePaths.isFolder(file), let old = try? Data(contentsOf: file) else { continue }
            try keepInHistory(old, flow: flow, entry: file.deletingPathExtension().lastPathComponent)
        }
        for skill in visibleItems(in: folder) where FlowLayout.isSkillFolder(skill) {
            guard let old = try? Data(contentsOf: skillFile(in: skill)) else { continue }
            try keepInHistory(old, flow: flow, entry: skill.lastPathComponent)
        }
    }

    func historyFolder(flow: String, line: String) -> URL {
        historyRoot.appending(path: flow, directoryHint: .isDirectory).appending(
            path: line,
            directoryHint: .isDirectory
        )
    }

    /// The history folder of the file `path` of skill `line`.
    ///
    /// It is `<line>/.versions/<path>` with `/` written `%2F`: hidden, so it is no version of
    /// `SKILL.md`, and not `.files-`, so removing kept skill folders never takes it.
    func fileHistoryFolder(flow: String, line: String, path: String) -> URL {
        let name = path.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "/", with: "%2F")
        return historyFolder(flow: flow, line: line).appending(path: Self.fileVersionsName, directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .isDirectory)
    }

    private static let fileVersionsName = ".versions"

    /// Saves `text` as the newest version of `entry` (a line id, or `flow.json`) and drops versions
    /// beyond the limit.
    func keepInHistory(
        _ text: Data,
        flow: String,
        entry: String,
        fileExtension: String = FlowFile.lineExtension
    ) throws(FlowStoreError) {
        try keepVersion(text, in: historyFolder(flow: flow, line: entry), fileExtension: fileExtension)
    }

    /// Saves `data` as the newest version in the history folder `folder`, `<stamp>.<fileExtension>`
    /// or a bare `<stamp>`, noting who wrote it, and drops versions beyond ``historyLimit``.
    func keepVersion(_ data: Data, in folder: URL, fileExtension: String?) throws(FlowStoreError) {
        let name = { (date: Date) in fileExtension.map { "\(Self.stamp(date)).\($0)" } ?? Self.stamp(date) }
        var date = now()
        var file = folder.appending(path: name(date), directoryHint: .notDirectory)
        // Two saves in the same millisecond still keep both, in order.
        while FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            date += 0.001
            file = folder.appending(path: name(date), directoryHint: .notDirectory)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try AtomicFile.write(data, to: file)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        var authors = FlowVersionAuthors.read(in: folder)
        let read = authors
        authors.versions[Self.stamp(of: file)] = authors.author(of: data)
        for old in historyFiles(in: folder).dropLast(Self.historyLimit) {
            try? FileManager.default.removeItem(at: old)
            authors.versions[Self.stamp(of: old)] = nil
        }
        if authors != read {
            authors.write(in: folder)
        }
    }

    /// Notes `author` as who wrote `data`, now on disk, for the version it becomes in the history
    /// folder `folder`.
    func noteAuthor(of data: Data, by author: FlowVersionAuthor, in folder: URL) {
        var authors = FlowVersionAuthors.read(in: folder)
        let current = FlowVersionAuthors.Current(digest: data.sha256Hex, by: author.mark)
        guard authors.current != current else { return }
        authors.current = current
        authors.write(in: folder)
    }

    /// Moves a removed skill folder into the history of `entry`, as `.files-<stamp>`: hidden, so it
    /// is neither a version nor counted against the limit, but its scripts and other files stay.
    ///
    /// A symlinked folder moves as the link: the user's real folder stays where it is.
    ///
    /// - Returns: The kept folder's name.
    func keepFolderInHistory(_ folder: URL, flow: String, entry: String) throws(FlowStoreError) -> String {
        let history = historyFolder(flow: flow, line: entry)
        var date = now()
        var kept = history.appending(path: ".files-\(Self.stamp(date))", directoryHint: .isDirectory)
        while FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)) {
            date += 0.001
            kept = history.appending(path: ".files-\(Self.stamp(date))", directoryHint: .isDirectory)
        }
        do {
            try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: PathKey.plain(folder), toPath: PathKey.plain(kept))
        } catch {
            throw .writeFailed(path: folder.path(percentEncoded: false), reason: error.localizedDescription)
        }
        let folders =
            ((try? FileManager.default.contentsOfDirectory(atPath: history.path(percentEncoded: false))) ?? [])
            .filter { $0.hasPrefix(".files-") }.sorted()
        for old in folders.dropLast(Self.keptFolderLimit) {
            // A kept symlink goes as the link, never its target.
            try? FileManager.default.removeItem(
                atPath: PathKey.plain(history.appending(path: old, directoryHint: .notDirectory))
            )
        }
        return kept.lastPathComponent
    }

    /// Removed skill folders kept per line; each holds every file of the skill, so fewer than versions.
    private static let keptFolderLimit = 5

    /// History files of one line or `flow.json`, oldest first.
    private func historyFiles(in folder: URL) -> [URL] {
        visibleItems(in: folder)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The stamp a version file is named by, without its extension.
    static func stamp(of file: URL) -> String {
        file.deletingPathExtension().lastPathComponent
    }

    /// `yyyyMMdd-HHmmss-SSS` in UTC: sorts by time as text and has no `:` for Finder.
    static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        let millis = (parts.nanosecond ?? 0) / 1_000_000
        return String(
            format: "%04d%02d%02d-%02d%02d%02d-%03d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0,
            parts.second ?? 0,
            millis
        )
    }
}
