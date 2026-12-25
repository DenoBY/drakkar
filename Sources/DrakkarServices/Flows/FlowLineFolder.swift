import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Reads and writes the files of a line's folder besides the one that holds its text.
///
/// Hidden files and folders (`.git`, `.DS_Store`, Drakkar's own `.tmp` files) are not part of
/// it. A symlink inside the folder is skipped, never followed: it may point anywhere on this Mac,
/// a key or a whole home folder, and a line's files go into plugins. The folder itself
/// may be a symlink (kept in dotfiles).
package enum FlowLineFolder {
    /// The most files a line's folder holds besides its text.
    package static let fileLimit = 200
    /// The most bytes those files hold together; every snapshot of the flows carries them.
    package static let byteLimit = 8 << 20

    /// The files of a folder and what was not read.
    package struct Contents: Sendable, Hashable {
        /// Sorted by path.
        package var files: [FlowLineFile]
        /// Paths left out, with why, such as `notes.md (a symlink)`.
        package var skipped: [String]
    }

    /// Reads every file of the folder `folder` but its top `mainFile`.
    ///
    /// - Throws: `FlowFileError` (`folderTooBig`, `unreadable`) named `<name>/<mainFile>`.
    package static func read(_ folder: URL, mainFile: String) throws(FlowFileError) -> Contents {
        let base = folder.resolvingSymlinksInPath()
        let error = { (problem: FlowFileError.Problem) in
            FlowFileError(file: "\(folder.lastPathComponent)/\(mainFile)", problem: problem)
        }
        guard let enumerator = FileManager.default.enumerator(atPath: base.path(percentEncoded: false)) else {
            throw error(.unreadable("the folder cannot be listed"))
        }
        var files: [FlowLineFile] = []
        var skipped: [String] = []
        var bytes = 0
        while let path = enumerator.nextObject() as? String {
            let type = enumerator.fileAttributes?[.type] as? FileAttributeType
            if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
                if type == .typeDirectory { enumerator.skipDescendants() }
                continue
            }
            if path.equalsIgnoringCase(mainFile) || type == .typeDirectory { continue }
            guard type == .typeRegular else {
                skipped.append(type == .typeSymbolicLink ? "\(path) (a symlink)" : "\(path) (not a file)")
                continue
            }
            let tooBig = error(.folderTooBig(files: fileLimit, megabytes: byteLimit >> 20))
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
            files.append(
                FlowLineFile(
                    path: path,
                    data: data,
                    digest: data.sha256Hex,
                    executable: permissions & 0o111 != 0
                )
            )
        }
        return Contents(files: files.sorted { $0.path < $1.path }, skipped: skipped)
    }

    /// Writes `files` into `folder`, executable ones with `rwxr-xr-x`, the rest with `rw-r--r--`.
    ///
    /// A path that is absolute, climbs out with `..` or is hidden is skipped, and so is one where a
    /// symlink already sits at the file or at a folder on its way: as on reading, a symlink is not
    /// part of the line, and writing or changing permissions through it would reach outside.
    ///
    /// - Throws: The file system's error.
    package static func write(_ files: [FlowLineFile], into folder: URL, besides mainFile: String) throws {
        let manager = FileManager.default
        for file in files
        where FlowLineFile.isSafe(file.path, besides: mainFile) && !passesSymlink(file.path, in: folder) {
            let url = folder.appending(path: file.path, directoryHint: .notDirectory)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AtomicFile.write(file.data, to: url, mode: file.executable ? 0o755 : 0o644)
        }
    }

    /// Whether the file `path` inside `folder`, or a folder on its way, is a symlink.
    static func passesSymlink(_ path: String, in folder: URL) -> Bool {
        var url = folder
        for part in path.split(separator: "/") {
            url = url.appending(path: String(part))
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path(percentEncoded: false))) != nil {
                return true
            }
        }
        return false
    }
}
