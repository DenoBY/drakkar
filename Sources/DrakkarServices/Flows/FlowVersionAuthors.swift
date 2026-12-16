import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Who wrote the versions in one history folder, kept in its hidden `.authors.json` (`{"version": 1, …}`), and who
/// wrote the text now on disk, by its SHA-256, so the version it becomes is named too.
///
/// It only names versions in History; a missing, unreadable or newer file names none.
struct FlowVersionAuthors: Codable, Sendable, Equatable {
    private static let log = DrakkarLog(.flows)

    /// Name of the file in a history folder.
    static let fileName = ".authors.json"

    /// The text on disk as this store last wrote it.
    struct Current: Codable, Sendable, Equatable {
        var digest: String
        /// A ``FlowVersionAuthor/mark``.
        var by: String
    }

    var current: Current?
    /// The ``FlowVersionAuthor/mark`` of each version, by its stamp.
    var versions: [String: String] = [:]

    /// The authors of the history folder `folder`; empty when it has none or it does not read.
    static func read(in folder: URL) -> FlowVersionAuthors {
        file(in: folder).read().content ?? FlowVersionAuthors()
    }

    /// Who wrote `data`, about to become a version: whoever this store last wrote it for, outside
    /// Drakkar when it changed on disk since, `nil` when the store never noted who wrote it.
    func author(of data: Data) -> String? {
        guard let current else { return nil }
        return current.digest == data.sha256Hex ? current.by : FlowVersionAuthor.outside.mark
    }

    /// Saves the authors into the history folder `folder`, a broken file set aside first; a failure only loses
    /// names.
    func write(in folder: URL) {
        let file = Self.file(in: folder)
        do throws(VersionedFileError) {
            _ = try file.contentToChange()
            try file.write(self)
        } catch {
            Self.log.error("Keeping who wrote a version failed", detail: error.sentence)
        }
    }

    static func file(in folder: URL) -> VersionedFile<FlowVersionAuthors> {
        VersionedFile(url: folder.appending(path: fileName, directoryHint: .notDirectory), versions: Versions.self)
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }
}
