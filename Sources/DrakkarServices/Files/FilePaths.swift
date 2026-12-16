import Foundation

/// Whether a path on this Mac is a folder.
package enum FilePaths {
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
