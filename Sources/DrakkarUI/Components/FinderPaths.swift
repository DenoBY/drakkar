import AppKit
import DrakkarModel

/// What Finder can show of a path: Finder is this Mac's, and so is the disk it is looked for on.
@MainActor
package enum FinderPaths {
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

    /// The folder an open or save panel starts in for `folder`: it, or the nearest folder above it on this Mac; the
    /// home folder when only `/` is left of it or there is none.
    ///
    /// Given a `directoryURL` that is not on this Mac, such as a server's path, the panel opens in the folder where
    /// any open panel of the app was last.
    package static func panelStart(_ folder: URL?) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let folder else { return home }
        let nearest = nearestFolder(to: folder)
        return nearest.pathComponents.count > 1 ? nearest : home
    }

    /// ``panelStart(_:)`` of the folder at `path`, which may start with `~`; the home folder for `nil` or a blank path.
    package static func panelStart(folderPath path: String?) -> URL {
        panelStart(url(of: path, directoryHint: .isDirectory))
    }

    /// ``panelStart(_:)`` of the folder the file at `path` is in, such as an agent's program; the home folder for
    /// `nil` or a blank path.
    package static func panelStart(besideFile path: String?) -> URL {
        panelStart(url(of: path, directoryHint: .notDirectory)?.deletingLastPathComponent())
    }

    private static func url(of path: String?, directoryHint: URL.DirectoryHint) -> URL? {
        let path = path?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !path.isEmpty else { return nil }
        return URL(filePath: PathKey.expandingTilde(path, localHome: NSHomeDirectory()), directoryHint: directoryHint)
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
