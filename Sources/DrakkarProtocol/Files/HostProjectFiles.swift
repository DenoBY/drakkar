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
/// `CancellationError`; anything else is the call's `HostError`, such as `offline`.
package struct HostProjectFiles: ProjectFiles, FileReader {
    private let client: HostClient

    /// Reaches the machine through `client`.
    package init(client: HostClient) {
        self.client = client
    }

    package func list(in root: URL, isRepository: Bool) async throws -> FileListing {
        try await perform(.list(root: root, isRepository: isRepository), as: FileListing.self)
    }

    package func list(in root: URL, leavingOut folders: Set<String>) async throws -> FileListing {
        try await perform(.listLeavingOut(root: root, folders: folders), as: FileListing.self)
    }

    package func entries(of folder: URL) async throws -> [FolderEntry] {
        try await perform(.entries(folder: folder), as: [FolderEntry].self)
    }

    package func ignoredFiles(_ entries: [String], in root: URL, limit: Int, includingExcluded: Bool) async throws
        -> [String]
    {
        try await perform(
            .ignoredFiles(entries: entries, root: root, limit: limit, includingExcluded: includingExcluded),
            as: [String].self
        )
    }

    package func read(_ file: URL) async throws -> Data {
        try await perform(.read(file: file), as: Data.self)
    }

    package func read(_ file: URL, limit: Int) async -> Data? {
        (try? await perform(.readPrefix(file: file, limit: limit), as: Data?.self)) ?? nil
    }

    package func size(of file: URL) async throws -> Int? {
        try await perform(.size(file: file), as: Int?.self)
    }

    package func modificationDate(of file: URL) async throws -> Date? {
        try await perform(.modificationDate(file: file), as: Date?.self)
    }

    package func snapshot(_ file: URL, readingAtMost limit: Int) async throws -> DiskSnapshot {
        try await perform(.snapshot(file: file, limit: limit), as: DiskSnapshot.self)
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
        do throws(HostError) {
            let opened = try await client.open(uploading: Array(data)) { stream in
                let call = FilesCall.write(file: file, expected: expectation, upload: stream)
                return (RPCMethod<FilesCall, StreamedAnswer>(call.method, changesState: call.changesState), call)
            }
            return try await StreamedAnswer.read(WriteOutcome.self, from: opened.stream)
        } catch {
            throw error.asThrownOnHost
        }
    }

    package func createFile(_ file: URL) async throws {
        _ = try await perform(.createFile(file: file), as: Empty.self)
    }

    package func move(_ source: URL, to destination: URL) async throws {
        _ = try await perform(.move(source: source, destination: destination), as: Empty.self)
    }

    package func trash(_ item: URL) async throws {
        _ = try await perform(.trash(item: item), as: Empty.self)
    }

    package func search(_ request: TextSearchRequest, in root: URL, isRepository: Bool, limit: Int) async throws
        -> [GrepLine]
    {
        let call = TextSearchCall(request: request, root: root, isRepository: isRepository, limit: limit)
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
                return try await client.call(RPCMethod<FilesCall, Result>(call.method, changesState: call.changesState), call)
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
