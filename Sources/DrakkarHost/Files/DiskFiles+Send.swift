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

/// Send to <machine> of the Files tree on this machine's disk: what a send takes from here, what it would write
/// over, and the write. Every path is one from the project's root and stays inside it, links included.
extension DiskFiles {
    /// Returns the files a send takes from `path` of `root`, a file or a folder, by path: regular files, and links to
    /// files inside `root`; git's own folder, a checkout of its own inside it (an agent's copy, whose `.git` is a
    /// file), links to folders and links out of `root` stay out.
    ///
    /// - Parameters:
    ///   - path: The file or folder, from `root`.
    ///   - root: The project's root on this machine.
    ///   - sha256: Hashes the bytes of each file.
    /// - Returns: The files, by path.
    /// - Throws: `ProjectFilesError.notFound` when nothing is at `path`, `.failed` for a path out of `root` or a
    ///   file that cannot be read; `HostError.refused(.tooLarge)` past ``FileSendPath/fileLimit`` files or
    ///   ``FileSendPath/byteLimit`` bytes, before any is read.
    func sendList(_ path: String, in root: URL, sha256: SHA256Source) throws -> [SentFile] {
        let base = Self.base(of: root)
        guard let parts = FileSendPath.parts(of: path) else { throw Self.outside(path) }
        guard !parts.contains(where: FileSendPath.isLeftOut) else { return [] }
        let start = base + "/" + path
        guard FileSendPath.contains(base, Self.realPath(Self.folder(of: start))) else { throw Self.outside(path) }
        var found = SendWalk(base: base)
        var info = stat()
        guard lstat(start, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { throw ProjectFilesError.notFound(path) }
            throw ProjectFilesError.failed(FileFailure.text(errno: errno))
        }
        var item = start
        if info.st_mode & S_IFMT == S_IFLNK {
            // The item itself may be a link: it goes as what it points to, inside the root only.
            item = Self.realPath(start)
            guard FileSendPath.contains(base, item), stat(item, &info) == 0 else { throw Self.outside(path) }
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: try found.walk(item, as: path)
        case S_IFREG: try found.add(item, as: path, size: Int(info.st_size))
        default: throw ProjectFilesError.failed("\(Self.name(of: path)) is neither a file nor a folder")
        }
        return try found.files.map { try Self.sentFile($0.path, at: $0.file, sha256: sha256) }
    }

    /// Returns what this machine holds at `paths` of `root`: the regular files among them, by path.
    ///
    /// Links inside `root` are followed; a path out of `root`, or with nothing or a folder there, is left out.
    func sendFacts(_ paths: [String], in root: URL, sha256: SHA256Source) throws -> [SentFile] {
        let base = Self.base(of: root)
        var found: [SentFile] = []
        for path in paths {
            guard let parts = FileSendPath.parts(of: path), !parts.contains(where: FileSendPath.isLeftOut) else {
                continue
            }
            let file = Self.realPath(base + "/" + path)
            var info = stat()
            guard FileSendPath.contains(base, file), stat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                continue
            }
            found.append(try Self.sentFile(path, at: file, sha256: sha256))
        }
        return found
    }

    /// Writes a file a send brings to `path` of `root`, its folders made, if the disk still holds what the
    /// sending client expects there; its executable bit follows `executable`, its other mode bits stay.
    ///
    /// - Parameters:
    ///   - data: The file's bytes.
    ///   - path: The file, from `root`.
    ///   - root: The project's root on this machine.
    ///   - executable: Whether the file runs as a program.
    ///   - expected: What the client saw there: nothing for a file it adds.
    /// - Returns: `.written`, or what is on disk instead of `expected`.
    /// - Throws: ``ProjectFilesError/failed(_:)`` for a path out of `root`, a folder in the way, or a failed write.
    func receive(
        _ data: Data,
        at path: String,
        in root: URL,
        executable: Bool,
        ifHolding expected: DiskExpectation
    ) async throws -> WriteOutcome {
        let base = Self.base(of: root)
        guard let parts = FileSendPath.parts(of: path), !parts.contains(where: FileSendPath.isLeftOut) else {
            throw Self.outside(path)
        }
        var folder = base
        for part in parts.dropLast() {
            folder = try Self.folder(named: String(part), in: folder, base: base, of: path)
        }
        // A link at the file's place is written through, as the editor writes one, only to a file inside the root.
        let target = try Self.target(of: URL(filePath: folder + "/" + parts[parts.count - 1]))
        let targetPath = target.path(percentEncoded: false)
        guard let targetFolder = Self.existingRealPath(target.deletingLastPathComponent().path(percentEncoded: false)),
            FileSendPath.contains(base, targetFolder + "/" + target.lastPathComponent)
        else {
            throw Self.outside(path)
        }
        var info = stat()
        if stat(targetPath, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
            throw ProjectFilesError.failed("\(Self.name(of: path)) is a folder there")
        }
        let outcome = try await write(data, to: target, ifHolding: expected)
        guard outcome == .written else { return outcome }
        // The write keeps a file's mode; the executable bit is the sending machine's.
        let mode = stat(targetPath, &info) == 0 ? info.st_mode : 0o644
        if chmod(targetPath, Self.mode(mode & 0o7777, executable: executable)) != 0 {
            throw ProjectFilesError.failed(Self.writeFailure(Descriptor.lastError))
        }
        return .written
    }

    /// `mode` with its executable bits set where it is readable, or all cleared.
    static func mode(_ mode: mode_t, executable: Bool) -> mode_t {
        executable ? mode | ((mode & 0o444) >> 2) : mode & ~0o111
    }

    // MARK: - Paths

    /// The project's root as `realpath(3)` gives it, without a trailing `/`: the base every path is checked against.
    private static func base(of root: URL) -> String {
        let path = realPath(root.path(percentEncoded: false))
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The folder `name` in `folder`, made when missing: a link to a folder inside `base` counts as one.
    ///
    /// - Throws: ``ProjectFilesError/failed(_:)`` for a file in the way, a link out of `base`, or a folder that
    ///   cannot be made.
    private static func folder(named name: String, in folder: String, base: String, of path: String) throws -> String {
        let next = folder + "/" + name
        var info = stat()
        guard lstat(next, &info) == 0 else {
            if mkdir(next, 0o777) != 0, errno != EEXIST {
                throw ProjectFilesError.failed(FileFailure.text(errno: errno))
            }
            return next
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return next
        case S_IFLNK:
            let resolved = realPath(next)
            guard FileSendPath.contains(base, resolved) else { throw outside(path) }
            guard stat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw ProjectFilesError.failed("\(name) is a file there")
            }
            return resolved
        default:
            throw ProjectFilesError.failed("\(name) is a file there")
        }
    }

    private static func folder(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "." }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }

    private static func name(of path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    private static func outside(_ path: String) -> ProjectFilesError {
        .failed("\(path) is outside the project")
    }

    /// The facts of the file at `file` a send compares, read whole.
    private static func sentFile(_ path: String, at file: String, sha256: SHA256Source) throws -> SentFile {
        let data: Data
        do {
            data = try Data(contentsOf: URL(filePath: file))
        } catch {
            throw ProjectFilesError.failed("\(name(of: path)): \(FileFailure.text(of: error))")
        }
        var hasher = sha256()
        data.withUnsafeBytes { hasher.update($0) }
        var info = stat()
        guard stat(file, &info) == 0 else {
            return SentFile(path: path, size: data.count, sha256: hasher.finalizeHex(), isExecutable: false)
        }
        return SentFile(
            path: path,
            size: data.count,
            sha256: hasher.finalizeHex(),
            isExecutable: info.st_mode & 0o100 != 0,
            modified: modifiedMillis(of: info)
        )
    }

    /// When the file of `info` last changed, in milliseconds since 1970.
    private static func modifiedMillis(of info: stat) -> Int64 {
        #if canImport(Darwin)
            let time = info.st_mtimespec
        #else
            let time = info.st_mtim
        #endif
        return Int64(time.tv_sec) * 1000 + Int64(time.tv_nsec) / 1_000_000
    }
}

/// The files a send takes from a folder, gathered as it is walked, with the limits of a send.
private struct SendWalk {
    /// The project's root as `realpath(3)` gives it.
    let base: String
    /// Each file by its path from the root, and where its bytes are.
    private(set) var files: [(path: String, file: String)] = []
    private var bytes = 0

    init(base: String) {
        self.base = base
    }

    /// Adds the files of `folder`, `path` from the root, and of its folders.
    mutating func walk(_ folder: String, as path: String) throws {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
        } catch {
            throw ProjectFilesError.failed("\(path): \(FileFailure.text(of: error))")
        }
        for name in names where !FileSendPath.isLeftOut(name) {
            let item = folder + "/" + name
            let itemPath = path + "/" + name
            var info = stat()
            guard lstat(item, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                // An agent's copy is a checkout of its own, never one of the files every machine keeps the same.
                guard !Self.isCheckout(item) else { continue }
                try walk(item, as: itemPath)
            case S_IFREG:
                try add(item, as: itemPath, size: Int(info.st_size))
            case S_IFLNK:
                // A link to a folder could lead back up: only links to files inside the root go.
                let target = DiskFiles.realPath(item)
                guard FileSendPath.contains(base, target), stat(target, &info) == 0, info.st_mode & S_IFMT == S_IFREG
                else { continue }
                try add(target, as: itemPath, size: Int(info.st_size))
            default:
                continue
            }
        }
    }

    /// True when `folder` is a git worktree, such as an agent's copy: its `.git` is a file.
    private static func isCheckout(_ folder: String) -> Bool {
        var info = stat()
        return lstat(folder + "/.git", &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// Adds the file at `file`, `path` from the root.
    ///
    /// - Throws: `HostError.refused(.tooLarge)` once the send outgrows its limits.
    mutating func add(_ file: String, as path: String, size: Int) throws {
        bytes += size
        guard files.count < FileSendPath.fileLimit, bytes <= FileSendPath.byteLimit else {
            throw HostError.refused(.tooLarge)
        }
        files.append((path, file))
    }
}
