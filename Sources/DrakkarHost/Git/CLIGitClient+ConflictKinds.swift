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

extension CLIGitClient {
    private static let linkMode = "120000"
    private static let submoduleMode = "160000"
    private static let regularModes: Set<String> = ["100644", "100755"]
    /// Bytes git looks at for a NUL to call a file binary; the editor looks as far.
    private static let binaryProbe = 8000

    /// The kinds of `terminal`, the conflicts of `stop` no edit resolves, read again only when they, their
    /// stages or the folders their names may stand for change.
    func conflictKinds(
        of terminal: [UnmergedEntry],
        among entries: [UnmergedEntry],
        stop: GitOperation,
        in repository: URL
    ) async throws -> [String: ConflictKind] {
        guard !terminal.isEmpty else { return [:] }
        let names = Set(terminal.flatMap { ConflictKind.ownerNames(of: $0.path) })
        let onDisk = names.filter { Self.isFolder($0, in: repository) }
        let stages = terminal.map { entry in
            [
                entry.path, entry.code, entry.oursMode, entry.theirsMode, entry.baseObject, entry.oursObject,
                entry.theirsObject,
            ].joined(separator: " ")
        }
        let key = ([stop.stopKey] + stages + onDisk.sorted()).joined(separator: "\u{0}")
        if let known = operationCache.kinds(of: repository, key: key) { return known }
        let folders = onDisk.union(try await foldersInIndex(names.subtracting(onDisk), in: repository))
        var texts = Set<String>()
        for entry in terminal where Self.bothRegular(entry) {
            guard try await isText(entry.oursObject, in: repository),
                try await isText(entry.theirsObject, in: repository)
            else { continue }
            texts.insert(entry.path)
        }
        let kinds = ConflictKind.kinds(of: terminal, among: entries, at: stop, folders: folders, texts: texts)
        operationCache.setKinds(kinds, of: repository, key: key)
        return kinds
    }

    /// True when both sides hold a regular file at the entry: only such a file may merge as text.
    private static func bothRegular(_ entry: UnmergedEntry) -> Bool {
        !entry.isSubmodule && regularModes.contains(entry.oursMode) && regularModes.contains(entry.theirsMode)
    }

    /// True when `path` is a folder in the work tree; a link to one is not.
    static func isFolder(_ path: String, in repository: URL) -> Bool {
        var info = stat()
        return lstat(repository.appending(path: path).path(percentEncoded: false), &info) == 0
            && info.st_mode & S_IFMT == S_IFDIR
    }

    /// True when anything is at `path` in the work tree, a link not followed.
    static func exists(_ path: String, in repository: URL) -> Bool {
        var info = stat()
        return lstat(repository.appending(path: path).path(percentEncoded: false), &info) == 0
    }

    /// The ones of `names` the index holds files under, as `name/file`.
    private func foldersInIndex(_ names: Set<String>, in repository: URL) async throws -> Set<String> {
        guard !names.isEmpty else { return [] }
        let printed = try await git(["ls-files", "-z"] + Self.pathspec(names.map { $0 + "/" }), in: repository)
        let paths = GitParser.pathList(printed.stdoutText)
        return names.filter { name in paths.contains { PathKey.isStrictlyInside($0, name) } }
    }

    /// The size of `object` in bytes.
    private func objectSize(_ object: String, in repository: URL) async throws -> Int {
        Int(Self.trimmed(try await git(["cat-file", "-s", object], in: repository))) ?? 0
    }

    /// True when the blob `object` reads as text, as the editor would open it.
    private func isText(_ object: String, in repository: URL) async throws -> Bool {
        guard try await objectSize(object, in: repository) <= TextReadLimit.bytes else { return false }
        return Self.readsAsText(try await git(["cat-file", "blob", object], in: repository).stdout)
    }

    /// True for bytes the editor decodes: no NUL near the start, UTF-8 after an optional byte order mark.
    private static func readsAsText(_ data: Data) -> Bool {
        guard !data.prefix(binaryProbe).contains(0) else { return false }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        return String(data: Data(body), encoding: .utf8) != nil
    }

    /// The lines of text: a last line without a line feed counts too.
    private static func lineCount(_ data: Data) -> Int {
        let feeds = data.count { $0 == 0x0A }
        return data.last.map { $0 == 0x0A ? feeds : feeds + 1 } ?? 0
    }

    /// What each side holds at the conflict of `entries`, of kind `kind`, at `stop`.
    func sideContents(
        of kind: ConflictKind,
        entries: [UnmergedEntry],
        at stop: GitOperation,
        in repository: URL
    ) async throws -> (branch: ConflictSideContent, incoming: ConflictSideContent) {
        var contents: [ConflictSide: ConflictSideContent] = [:]
        for side in ConflictSide.allCases {
            let stage = side.stage(at: stop)
            switch kind {
            case .fileAgainstFolder(let name, let fileSide):
                contents[side] =
                    side == fileSide
                    ? try await fileContent(of: entries[0], stage: stage, in: repository)
                    : .folder(files: try await filesUnder(name, in: repository).count)
            case .fileAgainstLink(let name, let fileSide):
                let link = entries.first { $0.path == name } ?? entries[0]
                let file = entries.first { $0.path != name } ?? entries[0]
                contents[side] =
                    side == fileSide
                    ? try await fileContent(of: file, stage: stage, in: repository)
                    : try await content(of: link, stage: stage, in: repository)
            default:
                contents[side] = try await content(of: entries[0], stage: stage, in: repository)
            }
        }
        return (contents[.branch] ?? .deleted, contents[.incoming] ?? .deleted)
    }

    /// What stage `stage` of `entry` holds: its link, its submodule commit, its text changed from the base, or
    /// its size.
    private func content(of entry: UnmergedEntry, stage: Int, in repository: URL) async throws
        -> ConflictSideContent
    {
        guard entry.has(stage: stage) else { return .deleted }
        let object = entry.object(at: stage)
        switch entry.mode(at: stage) {
        case Self.submoduleMode:
            return .commit(hash: object, subject: await submoduleSubject(of: object, at: entry.path, in: repository))
        case Self.linkMode:
            return .link(target: try await git(["cat-file", "blob", object], in: repository).stdoutText)
        default:
            let size = try await objectSize(object, in: repository)
            guard size <= TextReadLimit.bytes else { return .whole(bytes: size) }
            let data = try await git(["cat-file", "blob", object], in: repository).stdout
            guard Self.readsAsText(data) else { return .whole(bytes: size) }
            guard entry.has(stage: 1) else { return .changed(added: Self.lineCount(data), removed: 0) }
            let printed = try await git(["diff", "--numstat", "-z", entry.baseObject, object], in: repository)
            // Nothing printed: the same text as the base.
            guard let stat = GitParser.numstat(printed.stdoutText).first else { return .changed(added: 0, removed: 0) }
            guard let added = stat.additions, let removed = stat.deletions else { return .whole(bytes: size) }
            return .changed(added: added, removed: removed)
        }
    }

    /// The file of a file against a folder or a link, as stage `stage` of `entry` holds it.
    private func fileContent(of entry: UnmergedEntry, stage: Int, in repository: URL) async throws
        -> ConflictSideContent
    {
        guard entry.has(stage: stage) else { return .deleted }
        let object = entry.object(at: stage)
        let size = try await objectSize(object, in: repository)
        guard size <= TextReadLimit.bytes else { return .file(lines: nil, bytes: size) }
        let data = try await git(["cat-file", "blob", object], in: repository).stdout
        return .file(lines: Self.readsAsText(data) ? Self.lineCount(data) : nil, bytes: size)
    }

    /// The first line of the message of `commit` in the submodule at `path`; `nil` when its folder is not
    /// checked out or lacks the commit.
    private func submoduleSubject(of commit: String, at path: String, in repository: URL) async -> String? {
        let folder = repository.appending(path: path, directoryHint: .isDirectory)
        // Without its own repository git would read the parent's.
        guard Self.exists(path + "/.git", in: repository),
            let printed = try? await git(["log", "-1", "--format=%s", commit, "--"], in: folder, accepting: [0, 128]),
            printed.succeeded
        else { return nil }
        let subject = Self.trimmed(printed)
        return subject.isEmpty ? nil : subject
    }

    /// The index entries under the folder `name`.
    private func filesUnder(_ name: String, in repository: URL) async throws -> [IndexEntry] {
        let printed = try await git(GitParser.indexEntryArguments + Self.pathspec([name + "/"]), in: repository)
        return GitParser.indexEntries(printed.stdoutText)
    }

    /// What the work tree holds at the conflict of `entries`, of kind `kind`.
    func conflictDisk(of entries: [UnmergedEntry], kind: ConflictKind, in repository: URL) async throws
        -> ConflictDisk
    {
        let paths = entries.map(\.path)
        // Hashed as git would stage them, through a scratch index: a link is read, never followed, so neither
        // a dangling one nor one to a device holds anything up.
        let staged = try await withWorkTreeIndex(in: repository, trackedOnly: true, paths: paths) { environment in
            GitParser.indexEntries(
                try await git(
                    GitParser.indexEntryArguments + Self.pathspec(paths),
                    in: repository,
                    timeout: Self.snapshotTimeout,
                    environment: environment
                ).stdoutText
            )
        }
        var disk = ConflictDisk(
            workTree: Dictionary(
                staged.filter { $0.stage == 0 && paths.contains($0.path) }.map { ($0.path, $0) },
                uniquingKeysWith: { first, _ in first }
            )
        )
        switch kind {
        case .submodule:
            let folder = repository.appending(path: paths[0], directoryHint: .isDirectory)
            guard Self.exists(paths[0] + "/.git", in: repository) else { break }
            let head = try await git(["rev-parse", "--verify", "--quiet", "HEAD"], in: folder, accepting: [0, 1, 128])
            disk.submoduleHead = head.succeeded ? Self.trimmed(head) : nil
            let status = try await git(["status", "--porcelain", "-z"], in: folder)
            disk.submoduleChanged = !status.stdout.isEmpty
        case .fileAgainstFolder(let name, _):
            let folder = Self.pathspec([name + "/"])
            let edited = try await git(
                ["diff", "--name-only", "-z", "--no-renames", "--diff-filter=d"] + folder,
                in: repository
            )
            disk.folderEdited = GitParser.pathList(edited.stdoutText)
            // Without `--exclude-standard`: ignored files go with the folder too. A repository of its own is
            // listed as its folder, ending in `/`.
            let others = GitParser.pathList(
                try await git(["ls-files", "--others", "-z"] + folder, in: repository).stdoutText
            )
            disk.folderUntracked = others.filter { !$0.hasSuffix("/") }
            var repositories = others.filter { $0.hasSuffix("/") }
            repositories += try await filesUnder(name, in: repository).filter { $0.mode == Self.submoduleMode }
                .map { $0.path + "/" }
            if Self.exists(name + "/.git", in: repository) { repositories.append(name + "/") }
            disk.folderRepositories = repositories.sorted()
        default:
            break
        }
        return disk
    }
}
