import DrakkarModel
import Foundation

/// Reads the `.env` files in a project's root for the shared database warning.
package enum ProjectEnvFiles {
    /// A `.env` is a few lines; anything bigger is not one and is not read.
    private static let maximumSize = 1 << 20

    /// The texts of the root's `.env` and `.env.<name>` files by file name, templates left out.
    ///
    /// Bytes that are not UTF-8 are replaced, so a comment in another encoding keeps the file readable.
    /// A link is followed; a folder, an unreadable or an oversized file is skipped.
    ///
    /// - Parameter root: Root of the main checkout.
    /// - Returns: An empty dictionary when there are none.
    package static func read(in root: URL) -> [String: String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        var texts: [String: String] = [:]
        for name in names where SharedDatabaseWarning.isEnvFile(name) {
            let file = root.appending(path: name).resolvingSymlinksInPath()
            guard
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true, (values.fileSize ?? 0) <= maximumSize,
                let data = FileManager.default.contents(atPath: file.path(percentEncoded: false))
            else { continue }
            texts[name] = data.lossyUTF8
        }
        return texts
    }
}
