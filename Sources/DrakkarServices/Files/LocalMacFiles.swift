import DrakkarCore
import Foundation

/// ``MacFiles`` read from this Mac's disk.
package struct LocalMacFiles: MacFiles {
    /// Creates the reader.
    package init() {}

    package func existing(atPath path: String) -> URL? {
        FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path).standardizedFileURL : nil
    }

    package func item(at url: URL, followingLinks: Bool) throws -> MacFileItem {
        let target = followingLinks ? url.resolvingSymlinksInPath() : url
        let values = try target.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .typeIdentifierKey])
        let isFolder = values.isDirectory ?? false
        return MacFileItem(
            url: target,
            isFolder: isFolder,
            isExecutable: !isFolder && FileManager.default.isExecutableFile(atPath: target.path),
            size: values.fileSize ?? 0,
            typeIdentifier: values.typeIdentifier
        )
    }

    package func contents(of url: URL) throws -> Data {
        try Data(contentsOf: url, options: .mappedIfSafe)
    }
}
