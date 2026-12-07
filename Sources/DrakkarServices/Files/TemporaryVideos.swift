import Darwin
import DrakkarCore
import Foundation

/// Copies of videos on servers in this Mac's temporary folder, for the player.
///
/// Each copy has a folder of its own under the process's folder, `Drakkar-Video/<pid>/<uuid>/<file name>`, and the
/// folder goes with the copy. A Drakkar that quit without removing them leaves its folder to the next launch.
package struct TemporaryVideos: VideoCopies {
    /// The folder of every Drakkar's copies: Drakkar Dev and a scenario run beside the user's Drakkar.
    package let root: URL

    /// Creates the copies under `root`.
    package init(
        root: URL = FileManager.default.temporaryDirectory.appending(path: "Drakkar-Video", directoryHint: .isDirectory)
    ) {
        self.root = root
    }

    @concurrent
    package func copy(_ data: Data, name: String) async throws -> any VideoCopy {
        let folder = root.appending(path: "\(getpid())/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = TemporaryVideo(folder: folder, name: name)
        try data.write(to: copy.url)
        return copy
    }

    /// Removes the copies of the Drakkars no longer running, this one's from an earlier process with its number too.
    @concurrent
    package func removeLeftovers() async {
        let me = getpid()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        for name in names {
            // A folder of a process still running holds the copies its players play.
            if let pid = pid_t(name), pid != me, kill(pid, 0) == 0 || errno == EPERM { continue }
            try? FileManager.default.removeItem(at: root.appending(path: name))
        }
    }
}

/// A copy of a server's video in a folder of its own, which goes with it.
private final class TemporaryVideo: VideoCopy {
    let url: URL
    private let folder: URL

    init(folder: URL, name: String) {
        self.folder = folder
        url = folder.appending(path: name, directoryHint: .notDirectory)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }
}
