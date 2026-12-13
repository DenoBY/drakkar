import DrakkarModel
import DrakkarProtocol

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

/// ``ProjectFiles`` on the host's own disk and its `git` command line: what `files.*` and `search.text` run.
package struct DiskFiles: ProjectFiles, FileReader {
    /// Moves an item to the machine's trash.
    package typealias Trash = @Sendable (URL) throws -> Void

    let runner: any ProcessRunner
    private let moveToTrash: Trash

    /// Creates the files of a host.
    ///
    /// - Parameters:
    ///   - runner: Runs `git` for listings and search.
    ///   - trash: Where removed items go; by default nothing is taken.
    package init(runner: any ProcessRunner, trash: @escaping Trash = { _ in throw CocoaError(.featureUnsupported) }) {
        self.runner = runner
        moveToTrash = trash
    }

    package func read(_ file: URL) async throws -> Data {
        do {
            return try Data(contentsOf: file)
        } catch {
            throw ProjectFilesError.failed(FileFailure.text(of: error))
        }
    }

    package func read(_ file: URL, limit: Int) async -> Data? {
        let descriptor = open(file.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        // A missing or unreadable file shows as one without text; the caller says so.
        guard descriptor >= 0 else { return nil }
        let handle = Descriptor(descriptor)
        var data = Data()
        while data.count < limit {
            guard let piece = try? handle.piece(upTo: min(1 << 16, limit - data.count)) else { return nil }
            if piece.isEmpty { break }
            data.append(piece)
        }
        return data
    }

    package func size(of file: URL) async throws -> Int? {
        try status(of: file).map { Int($0.st_size) }
    }

    package func modificationDate(of file: URL) async throws -> Date? {
        guard let info = try status(of: file) else { return nil }
        #if canImport(Darwin)
            let time = info.st_mtimespec
        #else
            let time = info.st_mtim
        #endif
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000)
    }

    /// What is at `url`, links followed, as `FileManager.fileExists(atPath:isDirectory:)` tells it: `nil` when
    /// nothing can be found there.
    package static func kind(of url: URL) -> FileKind? {
        var info = stat()
        guard stat(url.path(percentEncoded: false), &info) == 0 else { return nil }
        return info.st_mode & S_IFMT == S_IFDIR ? .folder : .file
    }

    private func status(of file: URL) throws -> stat? {
        var info = stat()
        guard stat(file.path(percentEncoded: false), &info) != 0 else { return info }
        switch errno {
        case ENOENT, ENOTDIR: return nil
        case ELOOP: throw ProjectFilesError.failed("\(file.lastPathComponent) is a loop of symbolic links")
        case let code: throw ProjectFilesError.failed(FileFailure.text(errno: code))
        }
    }

    package func snapshot(_ file: URL, readingAtMost limit: Int) async throws -> DiskSnapshot {
        try snapshot(of: Self.target(of: file), readingAtMost: limit)
    }

    package func write(_ data: Data, to file: URL, ifUnchangedFrom expected: DiskSnapshot) async throws
        -> WriteOutcome
    {
        try await write(data, to: file, ifHolding: DiskExpectation(expected))
    }

    /// Replaces a file's bytes atomically if the disk still holds what the caller expects, as
    /// ``ProjectFiles/write(_:to:ifUnchangedFrom:)`` does, comparing the file with its hash.
    ///
    /// - Parameters:
    ///   - data: The new bytes.
    ///   - file: The file.
    ///   - expected: What the caller last read or wrote there.
    /// - Returns: `.written`, or what is on disk instead of `expected`.
    /// - Throws: ``ProjectFilesError/failed(_:)`` when reading or writing fails.
    package func write(_ data: Data, to file: URL, ifHolding expected: DiskExpectation) async throws -> WriteOutcome {
        // Writing to the link's own path would replace the link with a regular file.
        let target = try Self.target(of: file)
        let current = try snapshot(of: target, readingAtMost: max(DiskSnapshot.largestRead, expected.bytesToRead))
        // A file only measured cannot be compared, so it is never written over.
        if case .tooLarge = current { return .changed(current) }
        guard expected.matches(current) else { return .changed(current) }
        let path = target.path(percentEncoded: false)
        var info = stat()
        let mode = stat(path, &info) == 0 ? info.st_mode & 0o7777 : nil
        do {
            try data.write(to: target, options: .atomic)
            // An atomic write replaces the file, so an executable script would lose its mode.
            if let mode, chmod(path, mode) != 0 { throw Descriptor.lastError }
        } catch {
            throw ProjectFilesError.failed(Self.writeFailure(error))
        }
        return .written
    }

    /// Says why a write failed in the few words the editor's banner puts after the file name.
    ///
    /// `Couldn't save conn.py: permission denied.`
    static func writeFailure(_ error: any Error) -> String {
        if let posix = error as? POSIXError, let reason = posixReasons[posix.code.rawValue] { return reason }
        if let cocoa = error as? CocoaError, let reason = cocoaReasons[cocoa.code.rawValue] { return reason }
        return FileFailure.text(of: error)
    }

    private static let posixReasons: [Int32: String] = [
        EACCES: "permission denied", EPERM: "permission denied", ENOSPC: "the disk is full",
        EROFS: "the disk is read-only", ENOENT: "its folder is gone",
    ]

    private static let cocoaReasons: [Int: String] = [
        CocoaError.fileWriteNoPermission.rawValue: "permission denied",
        CocoaError.fileWriteOutOfSpace.rawValue: "the disk is full",
        CocoaError.fileWriteVolumeReadOnly.rawValue: "the disk is read-only",
        CocoaError.fileNoSuchFile.rawValue: "its folder is gone",
    ]

    /// Links followed at most, against a loop of links.
    static let maximumLinks = 32

    /// The file a path stands for: its folder resolved, then every symlink of the file itself
    /// followed, also to a target that does not exist yet (a broken link is written through,
    /// never replaced).
    ///
    /// A link's destination is joined as written, so a folder link on its way stays unresolved: whoever keeps the
    /// file inside a folder checks the real path of the result's folder.
    ///
    /// - Throws: ``ProjectFilesError/failed(_:)`` for a loop of links.
    static func target(of file: URL) throws -> URL {
        let folder = file.deletingLastPathComponent()
        var url = URL(filePath: realPath(folder.path(percentEncoded: false)), directoryHint: .isDirectory)
            .appending(path: file.lastPathComponent, directoryHint: .notDirectory)
        for _ in 0..<maximumLinks {
            guard let destination = linkDestination(url.path(percentEncoded: false)) else { return url }
            let next =
                destination.hasPrefix("/")
                ? URL(filePath: destination, directoryHint: .notDirectory)
                : url.deletingLastPathComponent().appending(path: destination, directoryHint: .notDirectory)
            url = next.standardizedFileURL
        }
        throw ProjectFilesError.failed("\(file.lastPathComponent) is a loop of symbolic links")
    }

    /// The path with every link resolved by `realpath(3)`; the path itself when it does not resolve.
    static func realPath(_ path: String) -> String {
        existingRealPath(path) ?? path
    }

    /// The path `url` leads to with every link followed, for the part of it that exists; the rest, a broken link
    /// included, as it is.
    static func realPathOfExistingPart(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        if let real = existingRealPath(path) { return real }
        guard url.pathComponents.count > 1 else { return path }
        let parent = realPathOfExistingPart(url.deletingLastPathComponent())
        return (parent.hasSuffix("/") ? parent : parent + "/") + url.lastPathComponent
    }

    /// Returns whether `path` is `folder` or inside it.
    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// `nil` when `path` does not exist.
    static func existingRealPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Where the link at `path` points, as it was written; `nil` for anything that is not a link.
    static func linkDestination(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = readlink(path, &buffer, buffer.count - 1)
        guard count >= 0 else { return nil }
        return String(validating: buffer.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    func snapshot(of file: URL, readingAtMost limit: Int) throws -> DiskSnapshot {
        var info = stat()
        if stat(file.path(percentEncoded: false), &info) != 0 {
            if errno == ENOENT || errno == ENOTDIR { return .missing }
        } else if Int(info.st_size) > limit {
            return .tooLarge(bytes: Int(info.st_size))
        }
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        } catch {
            throw ProjectFilesError.failed(FileFailure.text(of: error))
        }
        // The file may have grown between the look at its size and the read.
        return data.count > limit ? .tooLarge(bytes: data.count) : .bytes(data)
    }

    package func createFile(_ file: URL) async throws {
        let manager = FileManager.default
        let path = file.path(percentEncoded: false)
        guard !manager.fileExists(atPath: path) else { throw ProjectFilesError.alreadyExists(file.lastPathComponent) }
        do {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw ProjectFilesError.failed(FileFailure.text(of: error))
        }
        // Created only if still absent: an agent may write the file since the look above, and a plain
        // create would empty it.
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else {
            if errno == EEXIST { throw ProjectFilesError.alreadyExists(file.lastPathComponent) }
            throw ProjectFilesError.failed(FileFailure.text(errno: errno))
        }
        close(descriptor)
    }

    package func move(_ source: URL, to destination: URL) async throws {
        let manager = FileManager.default
        // A case-only rename on a case-insensitive disk finds the source at the destination.
        let caseOnly =
            source.path(percentEncoded: false).lowercased() == destination.path(percentEncoded: false).lowercased()
        guard caseOnly || !manager.fileExists(atPath: destination.path(percentEncoded: false)) else {
            throw ProjectFilesError.alreadyExists(destination.lastPathComponent)
        }
        do {
            try manager.moveItem(at: source, to: destination)
        } catch {
            throw ProjectFilesError.failed(FileFailure.text(of: error))
        }
    }

    package func trash(_ item: URL) async throws {
        do {
            try moveToTrash(item)
        } catch let refusal as HostError {
            // A machine without a trash refuses, and the client says so in its own words.
            throw refusal
        } catch {
            throw ProjectFilesError.failed(FileFailure.text(of: error))
        }
    }

    // MARK: - Git

    /// Runs `git` in `root` and returns what it printed.
    func git(_ arguments: [String], in root: URL) async throws -> String {
        let result = try await runner.run(gitRequest(arguments, in: root))
        guard result.succeeded else {
            throw ProjectFilesError.failed(Self.firstLine(result.stderrText))
        }
        return result.stdoutText
    }

    func gitRequest(_ arguments: [String], in root: URL) -> ProcessRequest {
        ProcessRequest(
            executable: "git",
            arguments: GitOptions.config + arguments,
            currentDirectory: root,
            environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"],
            timeout: .seconds(20)
        )
    }

    static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }
}
