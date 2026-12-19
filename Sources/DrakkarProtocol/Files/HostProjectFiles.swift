import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``ProjectFiles`` and ``FileReader`` of a machine: every operation is a `files.*` or `search.text` call its
/// host runs on its own disk.
///
/// Errors come back as the host threw them: `ProjectFilesError` as is, a cancelled call as
/// `CancellationError`; anything else is the call's `HostError`, such as `offline`. A call that reads, writes or
/// watches goes only from the files of a project (``serving(project:)``): the host refuses it otherwise.
package struct HostProjectFiles: ProjectFiles, FileReader {
    private let client: HostClient
    private let failed: CallFailure
    /// The root of the project the calls serve, which every call that reads, writes or watches names.
    private var project: String?

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - failed: Told of a read that failed, which answers as one of a file without text.
    package init(client: HostClient, failed: @escaping CallFailure = { _, _ in }) {
        self.client = client
        self.failed = failed
    }

    package func serving(project root: URL) -> HostProjectFiles {
        var files = self
        files.project = root.path(percentEncoded: false)
        return files
    }

    /// The same files for the calls of the project at `root`, as ``serving(project:)``; these without one.
    package func serving(_ root: URL?) -> HostProjectFiles {
        root.map(serving(project:)) ?? self
    }

    package func list(in root: URL, isRepository: Bool, excluded: ExcludedFolders) async throws -> FileListing {
        try await perform(
            .list(root: root, isRepository: isRepository, excluded: excluded, project: project),
            as: FileListing.self
        )
    }

    package func list(in root: URL, leavingOut folders: Set<String>, excluded: ExcludedFolders) async throws
        -> FileListing
    {
        try await perform(
            .listLeavingOut(root: root, folders: folders, excluded: excluded, project: project),
            as: FileListing.self
        )
    }

    package func entries(of folder: URL) async throws -> [FolderEntry] {
        try await perform(.entries(folder: folder), as: [FolderEntry].self)
    }

    package func ignoredFiles(_ entries: [String], in root: URL, limit: Int, excluded: ExcludedFolders?) async throws
        -> [String]
    {
        try await perform(
            .ignoredFiles(entries: entries, root: root, limit: limit, excluded: excluded, project: project),
            as: [String].self
        )
    }

    package func read(_ file: URL) async throws -> Data {
        try await perform(.read(file: file, project: project), as: Data.self)
    }

    package func read(_ file: URL, limit: Int) async -> Data? {
        let call = FilesCall.readPrefix(file: file, limit: limit, project: project)
        do {
            return try await perform(call, as: Data?.self)
        } catch is CancellationError {
            return nil
        } catch {
            // A file the host could not read shows as one without text; the caller says so.
            failed(call.method, error as? HostError ?? (error as? ProjectFilesError).map(HostError.files) ?? .internal)
            return nil
        }
    }

    /// Returns the repositories on the first level of `folder` on the machine, in no order; submodules and linked
    /// worktrees are not among them.
    package func nestedRepositories(in folder: URL) async throws -> [URL] {
        try await perform(.nestedRepositories(folder: folder), as: [URL].self)
    }

    /// Returns what is at `url` on the machine, links followed: `nil` when nothing is there.
    package func kind(of url: URL) async throws -> FileKind? {
        try await perform(.kind(path: url), as: FileKind?.self)
    }

    package func size(of file: URL) async throws -> Int? {
        try await perform(.size(file: file, project: project), as: Int?.self)
    }

    /// Returns the bytes `folder` and everything under it take on the host's disk, links not followed; `nil` when
    /// nothing is there.
    package func folderSize(of folder: URL) async throws -> Int64? {
        try await perform(.folderSize(folder: folder, project: project), as: Int64?.self)
    }

    package func modificationDate(of file: URL) async throws -> Date? {
        try await perform(.modificationDate(file: file, project: project), as: Date?.self)
    }

    package func snapshot(_ file: URL, readingAtMost limit: Int) async throws -> DiskSnapshot {
        try await perform(.snapshot(file: file, limit: limit, project: project), as: DiskSnapshot.self)
    }

    /// Returns the whole of `file`, `nil` when there is none.
    ///
    /// - Throws: As ``snapshot(_:readingAtMost:)``.
    package func contents(of file: URL) async throws -> Data? {
        guard case .bytes(let data) = try await snapshot(file, readingAtMost: .max) else { return nil }
        return data
    }

    package func write(_ data: Data, to file: URL, ifUnchangedFrom expected: DiskSnapshot) async throws
        -> WriteOutcome
    {
        let expectation = DiskExpectation(expected)
        let (client, project) = (client, project)
        do {
            // A change runs to its end on the host: its outcome is read to the end too, whatever the caller does.
            return try await toItsEnd {
                let opened = try await client.open(uploading: Array(data)) { stream in
                    let call = FilesCall.write(file: file, expected: expectation, upload: stream, project: project)
                    return (RPCMethod<FilesCall, StreamedAnswer>(call.method, changesState: call.changesState), call)
                }
                return try await StreamedAnswer.readOutcome(WriteOutcome.self, from: opened.stream)
            }
        } catch let error as HostError {
            throw error.asThrownOnHost
        }
    }

    /// Returns the files Send to <machine> takes from `path` of `root` on the machine, by path.
    ///
    /// - Throws: `HostError.refused(.tooLarge)` past the limits of ``FileSendPath``; `ProjectFilesError` as the
    ///   host threw it, such as for a path out of `root`.
    package func sendList(_ path: String, in root: URL) async throws -> [SentFile] {
        try await perform(.sendList(root: root, path: path, project: project), as: [SentFile].self)
    }

    /// Returns what the machine holds at `paths` of `root`: the files among them, by path.
    package func sendFacts(_ paths: [String], in root: URL) async throws -> [SentFile] {
        try await perform(.sendFacts(root: root, paths: paths, project: project), as: [SentFile].self)
    }

    /// Writes a file Send to <machine> brings to `path` of `root` on the machine, its folders made, if the disk
    /// still holds `expected`.
    ///
    /// - Returns: `.written`, or what is on disk instead of `expected`.
    /// - Throws: `ProjectFilesError` as the host threw it, such as for a path out of `root`; the call's `HostError`
    ///   otherwise.
    package func receive(
        _ data: Data,
        at path: String,
        in root: URL,
        executable: Bool,
        ifHolding expected: DiskExpectation
    ) async throws -> WriteOutcome {
        let (client, project) = (client, project)
        do {
            // A change runs to its end on the host: its outcome is read to the end too, whatever the caller does.
            return try await toItsEnd {
                let opened = try await client.open(uploading: Array(data)) { stream in
                    let call = FilesCall.receive(
                        root: root,
                        path: path,
                        executable: executable,
                        expected: expected,
                        upload: stream,
                        project: project
                    )
                    return (RPCMethod<FilesCall, StreamedAnswer>(call.method, changesState: call.changesState), call)
                }
                return try await StreamedAnswer.readOutcome(WriteOutcome.self, from: opened.stream)
            }
        } catch let error as HostError {
            throw error.asThrownOnHost
        }
    }

    package func createFile(_ file: URL) async throws {
        _ = try await perform(.createFile(file: file, project: project), as: Empty.self)
    }

    package func move(_ source: URL, to destination: URL) async throws {
        _ = try await perform(.move(source: source, destination: destination, project: project), as: Empty.self)
    }

    package func trash(_ item: URL) async throws {
        _ = try await perform(.trash(item: item, project: project), as: Empty.self)
    }

    package func search(_ request: TextSearchRequest, in root: URL, isRepository: Bool, limit: Int) async throws
        -> [GrepLine]
    {
        let call = TextSearchCall(
            request: request,
            root: root,
            isRepository: isRepository,
            limit: limit,
            project: project
        )
        do throws(HostError) {
            let opened = try await client.open(
                RPCMethod<TextSearchCall, StreamedAnswer>(TextSearchCall.method, changesState: false),
                call
            )
            return try await StreamedAnswer.read([GrepLine].self, from: opened.stream)
        } catch {
            throw error.asThrownOnHost
        }
    }

    private func perform<Result: Codable & Sendable>(_ call: FilesCall, as type: Result.Type) async throws -> Result {
        do throws(HostError) {
            guard call.streamsAnswer else {
                return try await client.call(
                    RPCMethod<FilesCall, Result>(call.method, changesState: call.changesState),
                    call
                )
            }
            let opened = try await client.open(
                RPCMethod<FilesCall, StreamedAnswer>(call.method, changesState: call.changesState),
                call
            )
            return try await StreamedAnswer.read(Result.self, from: opened.stream)
        } catch {
            throw error.asThrownOnHost
        }
    }
}

/// Review's rollback of blocks of a machine: `review.rollbackHunk` its host runs.
package struct HostBlockRollbacker: Sendable {
    private let client: HostClient

    /// Reaches the machine through `client`.
    package init(client: HostClient) {
        self.client = client
    }

    /// Rolls blocks of changes of a file back on the host, as `BlockRollbacker.rollBack(_:)` there does.
    ///
    /// - Parameter request: The file, its blocks and what they go back to.
    /// - Returns: Whether it was written and what became of the index, or that the file or the revision changed.
    /// - Throws: `BlockRollbackError`, `GitError`, `ProjectFilesError` as the host threw them; the call's
    ///   `HostError` otherwise.
    package func rollBack(_ request: BlockRollbackRequest) async throws -> BlockRollbackOutcome {
        do throws(HostError) {
            return try await client.call(
                RPCMethod<BlockRollbackRequest, BlockRollbackOutcome>(ReviewCall.rollbackHunk, changesState: true),
                request
            )
        } catch {
            throw error.asThrownOnHost
        }
    }
}
