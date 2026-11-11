import DrakkarModel
import Foundation
import os

private let requestLog = Logger(subsystem: "dev.drakkar", category: "automations")

/// The folder of requests, read by whoever takes them.
package struct AutomationRequestFolder: Sendable {
    /// The most bytes of one request: a prompt fits, a flood does not.
    private static let byteLimit = 256 * 1024
    /// The most requests looked at in one pass, so a flood cannot hold a pass up.
    private static let passLimit = 200

    /// The folder, for watching.
    package let url: URL

    /// Takes the folder in `folder`.
    package init(folder: AppSupportFolder) {
        url = AutomationPlaces(folder: folder).requests
    }

    /// Writes a request atomically.
    ///
    /// - Parameters:
    ///   - action: What is asked.
    ///   - now: The current moment.
    /// - Returns: The request.
    /// - Throws: `PersistenceError.writeFailed`.
    @discardableResult
    package func submit(_ action: AutomationRequest.Action, now: Date) throws(PersistenceError) -> AutomationRequest {
        let request = AutomationRequest(createdAt: now, action: action)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let file = file(of: request.id)
        do {
            try prepareFolder()
            try JSONFile.write(try encoder.encode(request), to: file, permissions: 0o600)
        } catch let error as PersistenceError {
            throw error
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
        return request
    }

    /// Returns the requests that can be read, oldest first; what cannot be one is removed for good.
    package func pending() -> [AutomationRequest] {
        let path = url.path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        // A dot starts an atomic write that has not finished.
        let requests = names.filter { !$0.hasPrefix(".") }.sorted().prefix(Self.passLimit).compactMap(read)
        return requests.sorted { $0.createdAt < $1.createdAt }
    }

    /// Removes a request that was taken.
    package func remove(_ request: AutomationRequest) {
        unlink(file(of: request.id).path(percentEncoded: false))
    }

    private func read(name: String) -> AutomationRequest? {
        let file = url.appending(path: name, directoryHint: .notDirectory)
        let path = file.path(percentEncoded: false)
        guard let data = Self.readRegularFile(atPath: path, limit: Self.byteLimit),
            let request = try? Self.decoder.decode(AutomationRequest.self, from: data),
            name == self.file(of: request.id).lastPathComponent
        else {
            requestLog.notice("An unreadable automation request was removed")
            unlink(path)
            return nil
        }
        return request
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Reads a file that is plain and small enough, following no link and waiting on no pipe.
    static func readRegularFile(atPath path: String, limit: Int) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { return nil }
        return try? handle.readToEnd() ?? Data()
    }

    private func prepareFolder() throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private func file(of id: UUID) -> URL {
        url.appending(path: "\(id.uuidString.lowercased()).json", directoryHint: .notDirectory)
    }
}
