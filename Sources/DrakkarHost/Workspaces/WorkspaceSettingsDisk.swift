import DrakkarLocalFiles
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

/// What reads the files of the projects' workspace settings for the maker: the host's disk, or a test's gate over it.
package protocol WorkspaceSettingsReading: Sendable {
    /// Reads the files of a project's workspace settings.
    ///
    /// - Parameters:
    ///   - project: The project's root.
    ///   - copyListFiles: The agents' copy-list files to look for, in order (``AgentRegistry/copyListFiles``).
    /// - Returns: What the files hold.
    func files(of project: URL, copyListFiles: [String]) async -> WorkspaceSettingsFiles
}

/// The files of the projects' workspace settings on the host's disk: `.drakkar/workspace/workspace.json`, the
/// agents' copy-list files and the scripts beside them.
package struct WorkspaceSettingsDisk: WorkspaceSettingsStore, WorkspaceSettingsReading {
    let log: DrakkarLog
    /// The machine's git, which tells what the main checkout's files are to it; `nil` tells nothing.
    let git: (any GitClient)?
    /// How long counting the sizes of ``notCopied(in:copy:)`` may take in all.
    let sizeBudget: Duration
    /// Lets one write of `workspace.json` read, compare and write at a time, in the order they asked.
    ///
    /// Two writes that read the same bytes would otherwise both pass the compare, and the later one would wipe out
    /// the earlier. One gate serves every project of the process: a write takes a moment.
    private static let gate = TurnGate()

    /// Reads and writes the files on this machine's disk.
    ///
    /// - Parameters:
    ///   - log: Where a `workspace.json` that is no JSON object is told of, and a git that cannot tell.
    ///   - git: The machine's git, for what the main checkout's files are to it; without one no file is visible to
    ///     git and none missed by new workspaces.
    ///   - sizeBudget: How long counting the sizes of what new workspaces miss may take in all.
    package init(log: DrakkarLog, git: (any GitClient)? = nil, sizeBudget: Duration = .seconds(2)) {
        self.log = log
        self.git = git
        self.sizeBudget = sizeBudget
    }

    @concurrent
    package func excludedDrakkarFolder(excludeFile: URL) async -> ExcludedDrakkarFolder {
        InfoExclude.drakkarFolder(in: excludeFile)
    }

    package func edit(_ edit: ExcludeEdit, excludeFile: URL) async throws(WorkspaceFilesError) {
        try await InfoExclude.apply(edit, to: excludeFile)
    }

    @concurrent
    package func copyMatches(_ patterns: [String], in project: URL) async -> [String: CopyMatch] {
        Dictionary(patterns.map { ($0, Self.match($0, in: project)) }) { first, _ in first }
    }

    @concurrent
    package func drakkarFolderFiles(in project: URL) async -> [String] {
        ScriptsFolder.files(in: project)
    }

    private static let slashes = ScalarSet(charactersIn: "/")

    /// What a copy pattern finds by a look at the folder it names.
    private static func match(_ pattern: String, in project: URL) -> CopyMatch {
        let trimmed = pattern.trimming(slashes)
        guard !pattern.hasPrefix("!"), !trimmed.isEmpty, !trimmed.contains("**") else { return .unknown }
        let isGlob = { (text: Substring) in text.contains { "*?[".contains($0) } }
        guard isGlob(Substring(trimmed)) else {
            var info = stat()
            guard stat(project.appending(path: trimmed).path(percentEncoded: false), &info) == 0 else {
                return .notFound
            }
            return info.st_mode & S_IFMT == S_IFDIR ? .folder : .file
        }
        let parts = trimmed.split(separator: "/")
        guard let name = parts.last, !parts.dropLast().contains(where: isGlob) else { return .unknown }
        let folder = project.appending(path: parts.dropLast().joined(separator: "/"), directoryHint: .isDirectory)
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        let count = entries.count { fnmatch(String(name), $0, 0) == 0 }
        return count == 0 ? .notFound : .files(count)
    }

    @concurrent
    package func files(of project: URL, copyListFiles: [String]) async -> WorkspaceSettingsFiles {
        Self.files(of: project, copyListFiles: copyListFiles, log: log)
    }

    /// Reads the files of a project's workspace settings, as ``files(of:copyListFiles:)`` does, on the caller's
    /// thread.
    package static func files(of project: URL, copyListFiles: [String], log: DrakkarLog) -> WorkspaceSettingsFiles {
        var files = WorkspaceSettingsFiles(scripts: ScriptsFolder.fingerprints(in: project))
        let config = project.appending(path: WorkspaceConfig.relativePath)
        do {
            files.config = try StoredFile.read(config)
        } catch {
            files.configReadFailure = .readFailed(
                path: PathKey.real(config),
                reason: error.reason
            )
        }
        if let bytes = files.config, (try? WorkspaceConfig.decode(bytes)) == nil {
            // A broken file must not stop New workspace; Drakkar's own settings apply meanwhile.
            log.error("Ignoring \(WorkspaceConfig.relativePath): it is not a JSON object")
        }
        for path in [WorkspaceConfig.relativePath] + copyListFiles {
            var info = stat()
            if stat(project.appending(path: path).path(percentEncoded: false), &info) == 0 {
                files.present.insert(path)
            }
        }
        // Each file is read once: `first` of a lazy `compactMap` reads its match twice, and a file removed between the
        // two reads stops the process.
        for file in copyListFiles {
            let path = project.appending(path: file).path(percentEncoded: false)
            if let data = FileManager.default.contents(atPath: path) {
                files.copyList = WorkspaceSettingsFiles.CopyListFile(file: file, text: data.lossyUTF8)
                break
            }
        }
        files.databaseEnvFiles = SharedDatabaseWarning.databaseEnvFiles(envFiles(in: project))
        return files
    }

    /// A `.env` is a few lines; anything bigger is not one and is not read.
    private static let maximumEnvFileSize = 1 << 20

    /// The texts of the root's `.env` and `.env.<name>` files by file name, templates left out.
    ///
    /// Bytes that are not UTF-8 are replaced, so a comment in another encoding keeps the file readable. A link is
    /// followed; a folder, an unreadable or an oversized file is skipped.
    static func envFiles(in root: URL) -> [String: String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        var texts: [String: String] = [:]
        for name in names where SharedDatabaseWarning.isEnvFile(name) {
            let path = root.appending(path: name).path(percentEncoded: false)
            var info = stat()
            guard
                stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maximumEnvFileSize,
                let data = FileManager.default.contents(atPath: path)
            else { continue }
            texts[name] = data.lossyUTF8
        }
        return texts
    }

    @concurrent
    @discardableResult
    package func write(_ write: WorkspaceConfigWrite, in project: URL) async throws(WorkspaceFilesError) -> Data? {
        let file = project.appending(path: WorkspaceConfig.relativePath)
        let home = PathKey.real(project)
        return try await Self.gate.run { () throws(WorkspaceFilesError) -> Data? in
            switch write {
            case .create(let config):
                return try Self.create(config, at: try Self.inside(home, PathKey.real(file), file))
            case .replace(let edit, let expected):
                return try Self.replace(file, in: home, expecting: expected) { current throws(WorkspaceFilesError) in
                    try Self.edited(current, by: edit, file: file)
                }
            case .remove(let expected):
                return try Self.replace(file, in: home, expecting: expected) { _ in nil }
            case .restore(let previous, let expected):
                return try Self.replace(file, in: home, expecting: expected) { _ in previous }
            }
        }
    }

    /// `path`, a real path `file` leads to, while it stays inside the real folder `home` of the project: a committed
    /// link may aim anywhere.
    ///
    /// - Throws: `WorkspaceFilesError.writeFailed` when it leads out of the project.
    private static func inside(_ home: String, _ path: String, _ file: URL) throws(WorkspaceFilesError) -> URL {
        guard PathKey.isStrictlyInside(path, home) else {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: "it leads out of the project")
        }
        return URL(filePath: path, directoryHint: .notDirectory)
    }

    /// Writes a new file; an existing one is left alone, the look and the write one step.
    ///
    /// - Returns: The bytes written.
    private static func create(_ config: WorkspaceConfig, at file: URL) throws(WorkspaceFilesError) -> Data {
        let path = file.path(percentEncoded: false)
        let data: Data
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            data = try encoded(config, file: file)
        } catch {
            throw .writeFailed(path: path, reason: ErrorText.of(error))
        }
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else {
            if errno == EEXIST { throw .configExists }
            throw .writeFailed(path: path, reason: ErrorText.of(errno: errno))
        }
        do {
            try Descriptor(descriptor).writeAll(data)
        } catch {
            throw .writeFailed(path: path, reason: ErrorText.of(error))
        }
        return data
    }

    /// `current` with the keys of `edit` changed and every other kept, laid out as the app writes the file.
    private static func edited(_ current: Data?, by edit: WorkspaceConfigEdit, file: URL) throws(WorkspaceFilesError)
        -> Data
    {
        var object: [String: JSONValue] = [:]
        if let current {
            let path = file.path(percentEncoded: false)
            let layout: VersionedFile<JSONValue> = stored(file)
            switch layout.decode(current) {
            case .content(.object(let read), _):
                object = read
            case .newer(let version), .older(let version):
                throw .writeFailed(path: path, reason: "it is of version \(version), which this Drakkar does not write")
            case .content, .missing, .unreadable, .broken:
                throw .readFailed(path: path, reason: "it is not a JSON object")
            }
        }
        apply(edit.setup.map(JSONValue.string), to: "setup", of: &object)
        apply(edit.teardown.map(JSONValue.string), to: "teardown", of: &object)
        apply(edit.fullSetup.map(JSONValue.string), to: "fullSetup", of: &object)
        apply(edit.copy.map(lines), to: "copy", of: &object)
        apply(edit.sync.map(lines), to: "sync", of: &object)
        apply(edit.removedPresets.map(lines), to: "removedPresets", of: &object)
        do {
            return try encoded(JSONValue.object(object), file: file)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
    }

    private static func lines(_ lines: [String]) -> JSONValue {
        .array(lines.map(JSONValue.string))
    }

    private static func apply(
        _ change: WorkspaceConfigChange<JSONValue>,
        to key: String,
        of object: inout [String: JSONValue]
    ) {
        switch change {
        case .unchanged: break
        case .set(let value): object[key] = value
        case .clear: object[key] = nil
        }
    }

    /// The layout of `file`: version 1, which it does not state, keys sorted, indented, slashes as they are.
    ///
    /// It is written here, in place, only while it holds the bytes the caller read.
    static func stored<Content>(_ file: URL) -> VersionedFile<Content> {
        VersionedFile(url: file, versions: ConfigVersions.self, stamp: .implied, mode: nil)
    }

    private enum ConfigVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// `value` as `file` holds it, with a newline at the end.
    ///
    /// No copy of an older file is kept beside it: the file is in the user's repository, where a copy would be one
    /// more file to commit and would change the hash of the scripts folder the user allowed.
    static func encoded<Content: Codable & Sendable>(_ value: Content, file: URL) throws(VersionedFileError)
        -> Data
    {
        var data = try stored(file).encode(value)
        data.append(Data("\n".utf8))
        return data
    }

    /// Replaces `file` with what `make` returns for its bytes, `nil` to delete it, while it holds `expected`.
    ///
    /// A linked file is written at its target, with the target's permissions, only while the target is inside the
    /// project's real folder `home`; deleting takes the link.
    ///
    /// - Returns: What `make` returned: the bytes written, `nil` when the file was deleted.
    private static func replace(
        _ file: URL,
        in home: String,
        expecting expected: Data?,
        with make: (Data?) throws(WorkspaceFilesError) -> Data?
    ) throws(WorkspaceFilesError) -> Data? {
        let folder = PathKey.real(file.deletingLastPathComponent())
        let entry = try inside(home, PathKey.joined(folder, file.lastPathComponent), file)
        let target: URL
        do {
            target = try DiskFiles.target(of: entry)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        let path = target.path(percentEncoded: false)
        let current: Data?
        do {
            current = try StoredFile.read(target)
        } catch {
            throw .writeFailed(path: path, reason: error.reason)
        }
        guard current == expected else { throw .changedMeanwhile }
        guard let data = try make(current) else {
            if current != nil, unlink(entry.path(percentEncoded: false)) != 0 {
                throw .writeFailed(path: path, reason: ErrorText.of(errno: errno))
            }
            return nil
        }
        let destination = try inside(home, PathKey.real(target), file)
        do {
            try writeInPlace(data, at: destination)
        } catch {
            throw .writeFailed(path: path, reason: ErrorText.of(error))
        }
        return data
    }

    /// Replaces the file at `target` in one step, keeping its permissions; a new file gets the default ones.
    private static func writeInPlace(_ data: Data, at target: URL) throws {
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try AtomicFile.write(data, to: target)
    }
}

extension WorkspaceConfigChange {
    /// The change with its value made by `transform`.
    fileprivate func map<Other>(_ transform: (Value) -> Other) -> WorkspaceConfigChange<Other> {
        switch self {
        case .unchanged: .unchanged
        case .set(let value): .set(transform(value))
        case .clear: .clear
        }
    }
}
