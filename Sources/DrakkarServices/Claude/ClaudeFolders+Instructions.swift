import CryptoKit
import DrakkarModel
import Foundation

extension ClaudeFolders {
    /// The user's instructions in the folder (`ClaudeInstructions`), with their bytes, which Drakkar syncs to the
    /// user's servers.
    ///
    /// A link to a file counts as the file; a folder behind a link is not walked.
    ///
    /// - Returns: The files, by path.
    /// - Throws: When a file of the instructions does not read.
    @concurrent
    package func instructionFiles() async throws -> [ClaudeInstructionFile] {
        let manager = FileManager.default
        var urls: [URL] = []
        for name in ClaudeInstructions.roots.sorted() {
            let url = root.appending(path: name)
            guard manager.fileExists(atPath: url.path) else { continue }
            urls.append(url)
            if let walk = manager.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) {
                urls += walk.compactMap { $0 as? URL }
            }
        }
        var files: [ClaudeInstructionFile] = []
        let base = root.standardizedFileURL.pathComponents.count
        for url in urls {
            let path = url.standardizedFileURL.pathComponents.dropFirst(base).joined(separator: "/")
            let real = url.resolvingSymlinksInPath()
            guard ClaudeInstructions.holds(path),
                (try? real.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            let content = try Data(contentsOf: real)
            files.append(
                ClaudeInstructionFile(
                    path: path,
                    sha256: SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined(),
                    executable: manager.isExecutableFile(atPath: real.path),
                    content: content
                )
            )
        }
        return files.sorted { $0.path < $1.path }
    }

    /// Claude Code's user settings, `nil` without the file.
    ///
    /// - Throws: When the file is there and does not read, or not as JSON: its proxy may be what a server needs.
    @concurrent
    package func settings() async throws -> JSONValue? {
        let data: Data
        do {
            data = try Data(contentsOf: settingsFile)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// The bytes of Claude Code's user settings, `nil` without the file or when it does not read, which is logged.
    @concurrent
    package func settingsData() async -> Data? {
        do {
            return try Data(contentsOf: settingsFile)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            DrakkarLog(.agents).error("Claude Code's settings do not read", error: error)
            return nil
        }
    }
}
