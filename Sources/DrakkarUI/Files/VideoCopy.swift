import Darwin
import Foundation

/// A copy of a video on a server in this Mac's temporary folder, for the player, which plays only files: the store
/// holds the video's bytes, as the host has no reading in pieces.
///
/// Each copy has a folder of its own under the process's folder, `Drakkar-Video/<pid>/<uuid>/<file name>`, and the
/// folder goes with the copy. A Drakkar that quit without removing them leaves its folder to the next launch.
package final class VideoCopy {
    /// The copy, under the file's own name: the player finds the format by its extension.
    let url: URL
    private let folder: URL

    private init(folder: URL, name: String) {
        self.folder = folder
        url = folder.appending(path: name, directoryHint: .notDirectory)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The folder of every Drakkar's copies: Drakkar Dev and a scenario run beside the user's Drakkar.
    nonisolated static let root = FileManager.default.temporaryDirectory.appending(
        path: "Drakkar-Video",
        directoryHint: .isDirectory
    )

    /// Writes the bytes of a video to a new copy, off the main actor.
    ///
    /// - Parameters:
    ///   - data: The video's bytes.
    ///   - name: The file name, with its extension.
    /// - Returns: The copy, removed from disk once it is released.
    /// - Throws: The error of making the folder or writing the file.
    static func make(_ data: Data, name: String) async throws -> VideoCopy {
        let folder = try await write(data, name: name)
        return VideoCopy(folder: folder, name: name)
    }

    @concurrent
    private nonisolated static func write(_ data: Data, name: String) async throws -> URL {
        let folder = root.appending(path: "\(getpid())/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try data.write(to: folder.appending(path: name, directoryHint: .notDirectory))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return folder
    }

    /// Removes the copies of the Drakkars no longer running, this one's from an earlier process with its number too.
    @concurrent
    package nonisolated static func removeLeftovers() async {
        let me = getpid()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        for name in names {
            // A folder of a process still running holds the copies its players play.
            if let pid = pid_t(name), pid != me, kill(pid, 0) == 0 || errno == EPERM { continue }
            try? FileManager.default.removeItem(at: root.appending(path: name))
        }
    }
}
