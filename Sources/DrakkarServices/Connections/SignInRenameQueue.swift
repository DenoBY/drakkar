import DrakkarCore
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
        guard let data = try? JSONFile.read(file) else { return [:] }
        do {
            return try JSONDecoder().decode([String: [ConnectionRename]].self, from: data)
        } catch {
            Self.log.error("The renames waiting for servers can't be read", error: error)
            return [:]
        }
    }

    /// Keeps `renames` in place of what the file held; none removes it.
    package func save(_ renames: [String: [ConnectionRename]]) {
        guard !renames.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        do {
            try JSONFile.write(JSONFile.encode(renames, for: file), to: file, permissions: 0o600)
        } catch {
            Self.log.error("The renames waiting for servers were not kept", error: error)
        }
    }
}
