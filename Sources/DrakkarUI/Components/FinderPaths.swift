import AppKit

/// What Finder can show of a path: Finder is this Mac's, and so is the disk it is looked for on.
@MainActor
enum FinderPaths {
    /// The folder at `path`, or the nearest one above it that is still there: Show where it was of a folder that
    /// is gone.
    static func nearestFolder(to path: URL) -> URL {
        nearest(to: path) { isFolder($0) }
    }

    /// `url`, or the nearest item above it that is still there: what Reveal in Finder shows of a file that is gone.
    static func nearestItem(to url: URL) -> URL {
        nearest(to: url) { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// True when a folder is at `url`.
    static func isFolder(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder)
            && isFolder.boolValue
    }

    private static func nearest(to url: URL, where isThere: (URL) -> Bool) -> URL {
        var item = url
        // Bounded by the depth of the path; `/` always exists.
        for _ in url.pathComponents {
            if isThere(item) { return item }
            item = item.deletingLastPathComponent()
        }
        return item
    }
}
