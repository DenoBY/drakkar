import Darwin
import Foundation

/// The spellings of a folder's path that programs print and compare.
package enum FilePaths {
    /// Returns the path without a trailing slash, as git and the agents record a working directory.
    package static func plainPath(of directory: URL) -> String {
        let path = directory.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Returns the path with symlinks resolved by `realpath(3)`.
    ///
    /// `URL.resolvingSymlinksInPath()` turns `/private/var` back into `/var`, the opposite of what git and
    /// the agents print. A path that does not exist, such as a session's working directory deleted since,
    /// resolves through the nearest folder above it that does, so both spellings of it still compare equal.
    package static func realPath(of directory: URL) -> String {
        let path = plainPath(of: directory)
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty, parent != path else { return path }
        return (realPath(of: URL(filePath: parent, directoryHint: .isDirectory)) as NSString)
            .appendingPathComponent((path as NSString).lastPathComponent)
    }

    /// True when `path` is a folder or a link to one.
    static func isFolder(atPath path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// True when `url` is a folder or a link to one.
    static func isFolder(_ url: URL) -> Bool {
        isFolder(atPath: url.path(percentEncoded: false))
    }
}
