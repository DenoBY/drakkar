import CryptoKit
import DrakkarCore
import Foundation

/// Reads and writes agent files below a folder without ever following a link.
///
/// A link is an entry of its own, compared by the path it holds; a folder on the way to a file that is
/// a link stops the write; a nested repository is skipped. So no read or write here reaches outside the
/// folder, such as the main checkout's `.claude` through a link an earlier Drakkar made.
enum AgentFileTree {
    /// Most files one scan takes; a larger tree is not synced.
    static let fileLimit = 20_000
    /// Prefix of the files a write stages next to the one it replaces.
    static let stagingPrefix = ".drakkar-carry-"

    enum Failure: Error, Equatable {
        case tooManyFiles
        /// A folder on the way is a link.
        case throughLink
        /// The file is not what the carry read: it changed meanwhile, or a folder stands in its way.
        case changedMeanwhile
        case io(String)
    }

    /// What a write puts in place.
    enum Content: Equatable {
        /// A regular file Drakkar staged, copied in by `clonefile` where the disk can.
        case file(URL, executable: Bool)
        case link(String)
        /// Joined contents, with the permission bits of the file they replace.
        case data(Data, mode: Int)
        case absent
    }

    /// What the file must still be for a write to go ahead.
    enum Expectation: Equatable {
        case anything
        case state(AgentFileState?)
    }

    // MARK: - Reading

    /// The agent files under `folder` in `roots`, by path relative to it.
    ///
    /// - Throws: `Failure.tooManyFiles` past ``fileLimit``.
    static func scan(_ folder: URL, roots: [String], set: AgentFileSet) throws(Failure) -> [String: AgentFileState] {
        var found: [String: AgentFileState] = [:]
        for root in roots where set.roots.contains(root) {
            try walk(root, in: folder, set: set, into: &found)
        }
        return found
    }

    private static func walk(
        _ relative: String,
        in folder: URL,
        set: AgentFileSet,
        into found: inout [String: AgentFileState]
    ) throws(Failure) {
        guard set.carries(relative) else { return }
        let full = path(relative, in: folder)
        guard let info = info(full) else { return }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            // Unreadable must not read as empty: the carry would delete what it could not see.
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: full)
            } catch {
                throw .io("cannot list \(relative): \(error.localizedDescription)")
            }
            // A repository of its own, such as a skill cloned there, has its own history.
            guard !names.contains(".git") else { return }
            for name in names.sorted() where !name.hasPrefix(stagingPrefix) {
                try walk(relative + "/" + name, in: folder, set: set, into: &found)
            }
        case S_IFREG, S_IFLNK:
            guard found.count < fileLimit else { throw .tooManyFiles }
            guard let state = state(atPath: full) else { throw .io("cannot read \(relative)") }
            found[relative] = state
        default:
            return
        }
    }

    /// The file or link at `relative` under `folder`; `nil` when there is none, it is a folder, or a
    /// folder on the way is a link.
    static func state(of relative: String, in folder: URL) -> AgentFileState? {
        guard !WorkspaceCopier.passesThroughLink(relative, in: folder) else { return nil }
        return state(atPath: path(relative, in: folder))
    }

    /// The contents of the file at `relative`, or the path a link there holds; `nil` for anything else,
    /// and when a folder on the way is a link.
    static func contents(of relative: String, in folder: URL) -> Data? {
        guard !WorkspaceCopier.passesThroughLink(relative, in: folder) else { return nil }
        let full = path(relative, in: folder)
        guard let info = info(full) else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: return linkDestination(full).map { Data($0.utf8) }
        case S_IFREG: return readFile(full)
        default: return nil
        }
    }

    /// The permission bits of the regular file at `relative`; `nil` for anything else.
    static func mode(of relative: String, in folder: URL) -> Int? {
        guard !WorkspaceCopier.passesThroughLink(relative, in: folder),
            let info = info(path(relative, in: folder)), (info.st_mode & S_IFMT) == S_IFREG
        else { return nil }
        return Int(info.st_mode & 0o7777)
    }

    static func state(atPath full: String) -> AgentFileState? {
        guard let info = info(full) else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFLNK:
            guard let destination = linkDestination(full) else { return nil }
            return AgentFileState(kind: .link, digest: digest(Data(destination.utf8)), isText: false)
        case S_IFREG:
            return fileState(full)
        default:
            return nil
        }
    }

    private static func fileState(_ full: String) -> AgentFileState? {
        let descriptor = open(full, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        var hasher = SHA256()
        var probe = Data()
        do {
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                if probe.count < AgentFileSet.binaryProbe {
                    probe.append(chunk.prefix(AgentFileSet.binaryProbe - probe.count))
                }
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        let isText = Int(info.st_size) <= AgentFileSet.textLimit && !probe.contains(0)
        return AgentFileState(
            kind: .file(executable: info.st_mode & S_IXUSR != 0),
            digest: hasher.finalize().map { String(format: "%02x", $0) }.joined(),
            isText: isText
        )
    }

    private static func readFile(_ full: String) -> Data? {
        let descriptor = open(full, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return try? handle.readToEnd() ?? Data()
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Staging

    /// Takes a stable copy of the file at `relative` under `folder` into `staging`, so the target and the
    /// snapshot get the same bytes however the file changes meanwhile.
    ///
    /// - Throws: `Failure.changedMeanwhile` when it no longer is `expected`.
    static func stage(
        _ relative: String,
        from folder: URL,
        expecting expected: AgentFileState?,
        into staging: URL
    ) throws(Failure) -> Content {
        guard let expected else { return .absent }
        guard !WorkspaceCopier.passesThroughLink(relative, in: folder) else { throw .throughLink }
        let full = path(relative, in: folder)
        switch expected.kind {
        case .link:
            guard let destination = linkDestination(full), state(atPath: full) == expected else {
                throw .changedMeanwhile
            }
            return .link(destination)
        case .file(let executable):
            try makeFolder(staging)
            let copy = staging.appending(path: stagingPrefix + UUID().uuidString, directoryHint: .notDirectory)
            let copyPath = copy.path(percentEncoded: false)
            guard Self.copyFile(full, to: copyPath) else { throw .changedMeanwhile }
            guard state(atPath: copyPath) == expected else {
                unlink(copyPath)
                throw .changedMeanwhile
            }
            return .file(copy, executable: executable)
        }
    }

    // MARK: - Writing

    /// Puts `content` at `relative` under `folder`, or deletes what is there for `.absent`, when what is
    /// there is still `expected`.
    ///
    /// Missing folders on the way are made; one that is a link stops the write. The new file is staged
    /// beside the old one and renamed over it, so a link there is replaced, never written through.
    /// A deleted file's folders that are left empty go too, up to the root's.
    ///
    /// - Throws: `Failure`.
    static func put(
        _ content: Content,
        at relative: String,
        in folder: URL,
        expecting expected: Expectation
    ) throws(Failure) {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw .io("not a relative path: \(relative)")
        }
        let creates = content != .absent
        let full = path(relative, in: folder)
        // Links on the way first, so nothing is read through one; folders are made only for a write that goes.
        let complete = try parents(of: components, in: folder, creating: false)
        if case .state(let state) = expected, (complete ? Self.state(atPath: full) : nil) != state {
            throw .changedMeanwhile
        }
        guard complete || creates else { return }
        _ = try parents(of: components, in: folder, creating: true)
        guard creates else {
            try remove(full)
            prune(components, in: folder)
            return
        }
        let parent = (full as NSString).deletingLastPathComponent
        let staged = parent + "/" + stagingPrefix + UUID().uuidString
        try write(content, to: staged)
        // Read once more right before the rename: an agent may have written it meanwhile.
        if case .state(let state) = expected, Self.state(atPath: full) != state {
            unlink(staged)
            throw .changedMeanwhile
        }
        guard rename(staged, full) == 0 else {
            let code = errno
            unlink(staged)
            // A folder where the file should be: it changed since the carry read it.
            throw code == EISDIR || code == ENOTEMPTY ? .changedMeanwhile : .io(String(cString: strerror(code)))
        }
    }

    /// Makes the folders on the way to `components`; false when one is missing and `creating` is off.
    private static func parents(of components: [String], in folder: URL, creating: Bool) throws(Failure) -> Bool {
        var current = folder.path(percentEncoded: false)
        if current.hasSuffix("/") { current.removeLast() }
        for component in components.dropLast() {
            current += "/" + component
            guard let info = info(current) else {
                guard creating else { return false }
                guard mkdir(current, 0o755) == 0 else { throw .io(lastError()) }
                continue
            }
            switch info.st_mode & S_IFMT {
            case S_IFLNK: throw .throughLink
            case S_IFDIR: continue
            default: throw .changedMeanwhile
            }
        }
        return true
    }

    private static func write(_ content: Content, to staged: String) throws(Failure) {
        switch content {
        case .file(let source, _):
            guard copyFile(source.path(percentEncoded: false), to: staged) else { throw .io(lastError()) }
        case .link(let destination):
            guard symlink(destination, staged) == 0 else { throw .io(lastError()) }
        case .data(let data, let mode):
            let attributes: [FileAttributeKey: Any] = [.posixPermissions: mode]
            guard FileManager.default.createFile(atPath: staged, contents: data, attributes: attributes) else {
                throw .io("cannot write \(staged)")
            }
        case .absent:
            return
        }
    }

    private static func remove(_ full: String) throws(Failure) {
        guard let info = info(full) else { return }
        guard (info.st_mode & S_IFMT) != S_IFDIR else { throw .changedMeanwhile }
        guard unlink(full) == 0 else { throw .io(lastError()) }
    }

    /// Removes the folders of a deleted file that are left empty, deepest first, keeping the root's.
    private static func prune(_ components: [String], in folder: URL) {
        var folders = components.dropLast()
        while folders.count > 1 {
            // rmdir takes only an empty folder, and never a link.
            guard rmdir(path(folders.joined(separator: "/"), in: folder)) == 0 else { return }
            folders = folders.dropLast()
        }
    }

    // MARK: - Helpers

    /// Makes `folder` and the folders above it that are missing.
    static func makeFolder(_ folder: URL) throws(Failure) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw .io(error.localizedDescription)
        }
    }

    static func path(_ relative: String, in folder: URL) -> String {
        let base = folder.path(percentEncoded: false)
        return base.hasSuffix("/") ? base + relative : base + "/" + relative
    }

    private static func info(_ full: String) -> stat? {
        var info = stat()
        return lstat(full, &info) == 0 ? info : nil
    }

    private static func linkDestination(_ full: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: full)
    }

    /// Copies a regular file, never what a link at `source` points to; a clone where the disk can.
    private static func copyFile(_ source: String, to destination: String) -> Bool {
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW_SRC | COPYFILE_CLONE | COPYFILE_EXCL)
        return copyfile(source, destination, nil, flags) == 0
    }

    private static func lastError() -> String {
        String(cString: strerror(errno))
    }
}
