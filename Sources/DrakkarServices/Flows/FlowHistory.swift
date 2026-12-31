import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// The flow history folder: earlier texts of lines, of the files of their folders and of `flow.json`, with who wrote
/// each, and removed folders of lines and flows.
struct FlowHistory: Sendable {
    private static let log = DrakkarLog(.flows)

    /// Versions kept per line.
    static let versionLimit = 20
    /// Removed folders kept per line; each holds every file of the line, so fewer than versions.
    private static let keptFolderLimit = 5
    private static let fileVersionsName = ".versions"

    let root: URL
    /// The clock that names history files.
    let now: @Sendable () -> Date

    /// The versions in the history folder `folder` that read as text, newest first.
    func versions(in folder: URL) -> [FlowLineVersion] {
        let authors = FlowVersionAuthors.read(in: folder)
        return files(in: folder).reversed().compactMap { file in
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

    /// Moves the history of the file `old` of `line` to `new`, unless `new` has one already.
    func moveFileHistory(of line: String, in flow: String, from old: String, to new: String) {
        let source = fileFolder(flow: flow, line: line, path: old)
        let target = fileFolder(flow: flow, line: line, path: new)
        guard FilePaths.isFolder(source), !FileManager.default.fileExists(atPath: PathKey.plain(target)) else {
            return
        }
        try? FileManager.default.moveItem(atPath: PathKey.plain(source), toPath: PathKey.plain(target))
    }

    /// The history folder of line `line`: its path with `/` written `%2F`, one folder a line.
    func folder(flow: String, line: String) -> URL {
        root.appending(path: flow, directoryHint: .isDirectory)
            .appending(path: Self.oneName(line), directoryHint: .isDirectory)
    }

    /// The history folder of the file `path` of `line`.
    ///
    /// It is `<line>/.versions/<path>`, the path as one name: hidden, so it is no version of the line's text, and not
    /// `.files-`, so removing kept folders never takes it.
    func fileFolder(flow: String, line: String, path: String) -> URL {
        folder(flow: flow, line: line).appending(path: Self.fileVersionsName, directoryHint: .isDirectory)
            .appending(path: Self.oneName(path), directoryHint: .isDirectory)
    }

    private static func oneName(_ path: String) -> String {
        path.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "/", with: "%2F")
    }

    /// Saves `text` as the newest version of `entry` (a line id, or `flow.json`) and drops versions
    /// beyond the limit.
    func keep(
        _ text: Data,
        flow: String,
        entry: String,
        fileExtension: String = "md"
    ) throws(FlowStoreError) {
        try keepVersion(text, in: folder(flow: flow, line: entry), fileExtension: fileExtension)
    }

    /// Saves `data` as the newest version in the history folder `folder`, `<stamp>.<fileExtension>`
    /// or a bare `<stamp>`, noting who wrote it, and drops versions beyond ``versionLimit``.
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
            try AtomicFile.write(data, to: file, mode: 0o600)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        var authors = FlowVersionAuthors.read(in: folder)
        let read = authors
        authors.versions[Self.stamp(of: file)] = authors.author(of: data)
        for old in files(in: folder).dropLast(Self.versionLimit) {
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

    /// Moves the folder of a removed line into the history of `entry`, as `.files-<stamp>`: hidden, so it
    /// is neither a version nor counted against the limit, but its scripts and other files stay.
    ///
    /// A symlinked folder moves as the link: the user's real folder stays where it is.
    ///
    /// - Returns: The kept folder's name.
    func keepFolder(_ folder: URL, flow: String, entry: String) throws(FlowStoreError) -> String {
        let history = self.folder(flow: flow, line: entry)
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
            throw .writeFailed(path: folder.path(percentEncoded: false), reason: ErrorText.of(error))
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

    /// Moves the folder of a deleted flow, or of one taken over from the format before, into its history whole, as
    /// `.folder-<stamp>`, symlinks as links: neither loses a user's file.
    func keepFlowFolder(_ folder: URL, flow: String) throws(FlowStoreError) {
        let history = root.appending(path: flow, directoryHint: .isDirectory)
        var date = now()
        var kept = history.appending(path: ".folder-\(Self.stamp(date))", directoryHint: .notDirectory)
        while FileManager.default.fileExists(atPath: PathKey.plain(kept)) || FlowLayout.isSymlink(kept) {
            date += 0.001
            kept = history.appending(path: ".folder-\(Self.stamp(date))", directoryHint: .notDirectory)
        }
        do {
            try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: PathKey.plain(folder), toPath: PathKey.plain(kept))
        } catch {
            throw .writeFailed(path: folder.path(percentEncoded: false), reason: ErrorText.of(error))
        }
    }

    /// Gives line `line` of today's format the versions its old line `old` had, `translate` making each text the files it
    /// is now; a version it has already stays, so doing it twice changes nothing.
    func takeOver(
        _ old: String,
        as line: String,
        in flow: String,
        _ translate: (String) -> (text: String, files: [FlowLineFile])?
    ) {
        let source = folder(flow: flow, line: old)
        let target = folder(flow: flow, line: line)
        let authors = FlowVersionAuthors.read(in: source)
        var last: [String: Data] = [:]
        for file in files(in: source) {
            guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8),
                let now = translate(text)
            else { continue }
            let stamp = Self.stamp(of: file)
            var versions = [(target, "\(stamp).md", Data(now.text.utf8))]
            versions += now.files.map { (fileFolder(flow: flow, line: line, path: $0.path), stamp, $0.data) }
            for (folder, name, data) in versions where last[folder.path] != data {
                last[folder.path] = data
                copy(data, by: authors.versions[stamp], named: name, stamp, into: folder)
            }
        }
        // A skill's other files had versions of their own, as they are.
        let own = source.appending(path: Self.fileVersionsName, directoryHint: .isDirectory)
        for folder in FlowLayout.visibleItems(in: own) {
            let copy = target.appending(path: Self.fileVersionsName).appending(path: folder.lastPathComponent)
            guard !FlowLayout.exists(copy) else { continue }
            try? FileManager.default.createDirectory(
                at: copy.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.copyItem(atPath: PathKey.plain(folder), toPath: PathKey.plain(copy))
        }
    }

    private func copy(_ data: Data, by author: String?, named name: String, _ stamp: String, into folder: URL) {
        let file = folder.appending(path: name, directoryHint: .notDirectory)
        guard !FlowLayout.exists(file) else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try AtomicFile.write(data, to: file, mode: 0o600)
        } catch {
            return Self.log.error("An earlier version of a line was not taken over", error: error)
        }
        guard let author else { return }
        var authors = FlowVersionAuthors.read(in: folder)
        authors.versions[stamp] = author
        authors.write(in: folder)
    }

    /// History files of one line or `flow.json`, oldest first.
    private func files(in folder: URL) -> [URL] {
        FlowLayout.visibleItems(in: folder)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The stamp a version file is named by, without its extension.
    private static func stamp(of file: URL) -> String {
        file.deletingPathExtension().lastPathComponent
    }

    /// `yyyyMMdd-HHmmss-SSS` in UTC: sorts by time as text and has no `:` for Finder.
    private static func stamp(_ date: Date) -> String {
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
