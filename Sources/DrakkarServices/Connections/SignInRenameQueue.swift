import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// The renames of connections each server's sign-ins still have to follow, kept in the data folder until the server
/// took them: a server offline at the rename may answer only after the app started again, and its next copy would
/// erase the sign-in under the old name.
///
/// Only the app writes it.
package struct SignInRenameQueue: Sendable {
    /// The name of the file in the data folder.
    package static let fileName = "connections-sign-in-renames.json"
    private static let log = DrakkarLog(.automations)

    /// The file.
    package let file: URL

    /// Takes the queue of the data folder `folder`.
    package init(folder: AppSupportFolder) {
        file = folder.url.appending(path: Self.fileName, directoryHint: .notDirectory)
    }

    /// The renames each server waits for, by its name, in order; empty when the file is missing or unreadable.
    package func load() -> [String: [ConnectionRename]] {
        switch stored.read() {
        case .missing, .unreadable:
            return [:]
        case .content(let renames, _):
            return renames
        case .newer(let version), .older(let version):
            Self.log.error("The renames waiting for servers are of version \(version), not 1")
        case .broken(let error):
            Self.log.error("The renames waiting for servers can't be read", error: error)
        }
        return [:]
    }

    /// Keeps `renames` in place of what the file held; none removes it.
    ///
    /// A broken file is set aside first; a newer, older or unreadable one is neither written over nor removed.
    package func save(_ renames: [String: [ConnectionRename]]) {
        let stored = stored
        do throws(VersionedFileError) {
            _ = try stored.contentToChange()
            if renames.isEmpty {
                try stored.remove()
            } else {
                try stored.write(renames)
            }
        } catch {
            Self.log.error("The renames waiting for servers were not kept", detail: error.sentence)
        }
    }

    /// The file: version 1, which it does not state, owner only.
    var stored: VersionedFile<[String: [ConnectionRename]]> {
        VersionedFile(url: file, versions: Versions.self, stamp: .implied, mode: 0o600)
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
