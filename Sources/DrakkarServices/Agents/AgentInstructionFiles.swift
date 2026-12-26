import CryptoKit
import DrakkarModel
import Foundation

/// The user's own instructions to an agent on this Mac, which Drakkar syncs to the user's servers.
package enum AgentInstructionFiles {
    /// Reads the files of `root` that are the user's instructions to an agent, with their bytes.
    ///
    /// A link to a file counts as the file; a folder behind a link is not walked.
    ///
    /// - Parameters:
    ///   - root: The agent's folder in the home, such as `~/.codex`.
    ///   - roots: The names in it that hold instructions.
    ///   - holds: Whether a path in it is one of them.
    /// - Returns: The files, by path.
    /// - Throws: When a file of the instructions does not read.
    @concurrent
    package static func read(
        in root: URL,
        roots: Set<String>,
        holds: @Sendable (String) -> Bool
    ) async throws -> [AgentInstructionFile] {
        let manager = FileManager.default
        var urls: [URL] = []
        for name in roots.sorted() {
            let url = root.appending(path: name)
            guard manager.fileExists(atPath: url.path) else { continue }
            urls.append(url)
            if let walk = manager.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) {
                urls += walk.compactMap { $0 as? URL }
            }
        }
        var files: [AgentInstructionFile] = []
        let base = root.standardizedFileURL.pathComponents.count
        for url in urls {
            let path = url.standardizedFileURL.pathComponents.dropFirst(base).joined(separator: "/")
            let real = url.resolvingSymlinksInPath()
            guard holds(path),
                (try? real.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            let content = try Data(contentsOf: real)
            files.append(
                AgentInstructionFile(
                    path: path,
                    sha256: SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined(),
                    executable: manager.isExecutableFile(atPath: real.path),
                    content: content
                )
            )
        }
        return files.sorted { $0.path < $1.path }
    }
}
