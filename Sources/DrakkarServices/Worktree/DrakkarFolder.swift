import CryptoKit
import DrakkarCore
import Foundation

/// The repository's `.drakkar/` folder: scripts that setup and teardown call, next to `workspace.json`.
package enum DrakkarFolder {
    /// The folder, relative to the repository root.
    package static let name = ".drakkar"

    /// SHA-256 of every file under `.drakkar/` except `workspace.json`, by path from the root.
    ///
    /// A file that cannot be read gets a fingerprint no content can have, so it never matches an approval.
    package static func fingerprints(in project: URL) -> [String: String] {
        let folder = project.appending(path: name, directoryHint: .isDirectory)
        let fileManager = FileManager.default
        guard let walker = fileManager.enumerator(atPath: folder.path(percentEncoded: false)) else { return [:] }
        var result: [String: String] = [:]
        for case let relative as String in walker {
            let url = folder.appending(path: relative)
            var isFolder: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder),
                !isFolder.boolValue, relative != "workspace.json"
            else { continue }
            if let data = fileManager.contents(atPath: url.path(percentEncoded: false)) {
                result["\(name)/\(relative)"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            } else {
                result["\(name)/\(relative)"] = "unreadable"
            }
        }
        return result
    }

    /// Copies the main checkout's `.drakkar/` into a workspace, replacing files the checkout brought, so
    /// the approved scripts are the ones that run.
    ///
    /// - Returns: The files that could not be copied.
    @concurrent
    static func mirror(from project: URL, to workspace: URL) async -> [FailedCopy] {
        let source = project.appending(path: name, directoryHint: .isDirectory)
        let destination = workspace.appending(path: name, directoryHint: .isDirectory)
        let fileManager = FileManager.default
        guard let paths = try? fileManager.subpathsOfDirectory(atPath: source.path(percentEncoded: false)) else {
            return []
        }
        var failures: [FailedCopy] = []
        for relative in paths {
            let from = source.appending(path: relative)
            let to = destination.appending(path: relative)
            var isFolder: ObjCBool = false
            guard fileManager.fileExists(atPath: from.path(percentEncoded: false), isDirectory: &isFolder) else {
                continue
            }
            do {
                if isFolder.boolValue {
                    try fileManager.createDirectory(at: to, withIntermediateDirectories: true)
                } else {
                    try fileManager.createDirectory(
                        at: to.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    if fileManager.fileExists(atPath: to.path(percentEncoded: false)) {
                        try fileManager.removeItem(at: to)
                    }
                    try fileManager.copyItem(at: from, to: to)
                }
            } catch {
                failures.append(FailedCopy(path: "\(name)/\(relative)", reason: error.localizedDescription))
            }
        }
        return failures
    }
}
