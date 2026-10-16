import CryptoKit
import DrakkarCore
import Foundation

/// Reads and writes the files of a skill's folder besides `SKILL.md`.
///
/// Hidden files and folders (`.git`, `.DS_Store`, Drakkar's own `.tmp` files) are not part of a
/// skill. A symlink inside the folder is skipped, never followed: it may point anywhere on this Mac,
/// a key or a whole home folder, and a skill's files go into plugins and exports. The folder itself
/// may be a symlink (kept in dotfiles).
package enum FlowSkillFolder {
    /// The most files a skill folder holds besides `SKILL.md`.
    package static let fileLimit = 200
    /// The most bytes those files hold together; every snapshot of the flows carries them.
    package static let byteLimit = 8 << 20

    /// The files of a folder and what was not read.
    package struct Contents: Sendable, Hashable {
        /// Sorted by path.
        package var files: [FlowSkillFile]
        /// Paths left out, with why, such as `notes.md (a symlink)`.
        package var skipped: [String]
    }

    /// Reads every file of the skill folder `folder` but its top `SKILL.md`.
    ///
    /// - Throws: `FlowFileError` (`skillFolderTooBig`, `unreadable`) named `<id>/SKILL.md`.
    package static func read(_ folder: URL) throws(FlowFileError) -> Contents {
        let base = folder.resolvingSymlinksInPath()
        let error = { (problem: FlowFileError.Problem) in
            FlowFileError(file: "\(folder.lastPathComponent)/\(FlowFile.skillFileName)", problem: problem)
        }
        guard let enumerator = FileManager.default.enumerator(atPath: base.path(percentEncoded: false)) else {
            throw error(.unreadable("the folder cannot be listed"))
        }
        var files: [FlowSkillFile] = []
        var skipped: [String] = []
        var bytes = 0
        while let path = enumerator.nextObject() as? String {
            let type = enumerator.fileAttributes?[.type] as? FileAttributeType
            if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
                if type == .typeDirectory { enumerator.skipDescendants() }
                continue
            }
            if path == FlowFile.skillFileName || type == .typeDirectory { continue }
            guard type == .typeRegular else {
                skipped.append(type == .typeSymbolicLink ? "\(path) (a symlink)" : "\(path) (not a file)")
                continue
            }
            let tooBig = error(.skillFolderTooBig(files: fileLimit, megabytes: byteLimit >> 20))
            // The size on disk is checked before reading, so a huge file is never loaded.
            let size = (enumerator.fileAttributes?[.size] as? Int) ?? 0
            guard files.count < fileLimit, bytes + size <= byteLimit else { throw tooBig }
            let url = base.appending(path: path, directoryHint: .notDirectory)
            guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)) else {
                throw error(.unreadable("\(path) cannot be read"))
            }
            // A file that grew since it was listed counts as it was read.
            bytes += data.count
            guard bytes <= byteLimit else { throw tooBig }
            let permissions = (enumerator.fileAttributes?[.posixPermissions] as? Int) ?? 0
            files.append(file(path: path, data: data, executable: permissions & 0o111 != 0))
        }
        return Contents(files: files.sorted { $0.path < $1.path }, skipped: skipped)
    }

    /// A file of a skill folder with its digest.
    package static func file(path: String, data: Data, executable: Bool = false) -> FlowSkillFile {
        FlowSkillFile(path: path, data: data, digest: digest(data), executable: executable)
    }

    /// Writes `files` into `folder`, executable ones with `rwxr-xr-x`, the rest with `rw-r--r--`.
    ///
    /// A path that is absolute, climbs out with `..` or is hidden is skipped, and so is one where a
    /// symlink already sits at the file or at a folder on its way: as on reading, a symlink is not
    /// part of the skill, and writing or changing permissions through it would reach outside.
    ///
    /// - Throws: The file system's error.
    package static func write(_ files: [FlowSkillFile], into folder: URL) throws {
        let manager = FileManager.default
        for file in files where isSafe(file.path) && !passesSymlink(file.path, in: folder) {
            let url = folder.appending(path: file.path, directoryHint: .notDirectory)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: url)
            try manager.setAttributes(
                [.posixPermissions: file.executable ? 0o755 : 0o644],
                ofItemAtPath: url.path(percentEncoded: false)
            )
        }
    }

    /// Whether the file `path` inside `folder`, or a folder on its way, is a symlink.
    private static func passesSymlink(_ path: String, in folder: URL) -> Bool {
        var url = folder
        for part in path.split(separator: "/") {
            url = url.appending(path: String(part))
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path(percentEncoded: false))) != nil {
                return true
            }
        }
        return false
    }

    /// Whether `path` stays inside the folder and is not hidden.
    package static func isSafe(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.hasPrefix("/") && !parts.isEmpty
            && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
            && path != FlowFile.skillFileName
    }

    /// The SHA-256 of `data` in hex.
    package static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
