import DrakkarCore
import Foundation
import os

/// Who wrote the versions in one history folder, kept in its hidden `.authors.json`, and who wrote
/// the text now on disk, by its SHA-256, so the version it becomes is named too.
///
/// It only names versions in History; a missing or unreadable file names none.
struct FlowVersionAuthors: Codable, Equatable {
    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

    /// Name of the file in a history folder.
    static let fileName = ".authors.json"

    /// The text on disk as this store last wrote it.
    struct Current: Codable, Equatable {
        var digest: String
        /// A ``FlowVersionAuthor/mark``.
        var by: String
    }

    var version = 1
    var current: Current?
    /// The ``FlowVersionAuthor/mark`` of each version, by its stamp.
    var versions: [String: String] = [:]

    /// The authors of the history folder `folder`; empty when it has none or it does not read.
    static func read(in folder: URL) -> FlowVersionAuthors {
        guard let data = try? Data(contentsOf: file(in: folder)),
            let read = try? JSONDecoder().decode(FlowVersionAuthors.self, from: data)
        else { return FlowVersionAuthors() }
        return read
    }

    /// Who wrote `data`, about to become a version: whoever this store last wrote it for, outside
    /// Drakkar when it changed on disk since, `nil` when the store never noted who wrote it.
    func author(of data: Data) -> String? {
        guard let current else { return nil }
        return current.digest == FlowSkillFolder.digest(data) ? current.by : FlowVersionAuthor.outside.mark
    }

    /// Saves the authors into the history folder `folder`; a failure only loses names.
    func write(in folder: URL) {
        do {
            try JSONFile.write(JSONFile.encode(self, for: Self.file(in: folder)), to: Self.file(in: folder))
        } catch {
            Self.log.error("Keeping who wrote a version failed: \(String(describing: error), privacy: .private)")
        }
    }

    private static func file(in folder: URL) -> URL {
        folder.appending(path: fileName, directoryHint: .notDirectory)
    }
}
