import DrakkarCore
import Foundation

/// Whether a language server has what it needs to find references across its project.
///
/// sourcekit-lsp finds references only in the index a build writes, and without one answers none
/// for every declaration; the other servers read the project's sources themselves.
package enum ProjectIndex {
    /// Returns whether the server of `key` can tell which members its project uses.
    @concurrent
    package static func isReady(for key: LanguageServerKey) async -> Bool {
        guard key.language == "swift" else { return true }
        return hasSwiftIndex(in: URL(filePath: key.root, directoryHint: .isDirectory))
    }

    /// Whether a build left an index store sourcekit-lsp reads for the project at `root`.
    ///
    /// SwiftPM writes it to `.build/<configuration>/index/store`, and sourcekit-lsp's own background
    /// indexing to the same place under `.build/index-build`. An Xcode project reaches sourcekit-lsp
    /// only through xcode-build-server, whose `buildServer.json` names the DerivedData folder; the
    /// DerivedData of a project found any other way is not trusted to be the one the server reads.
    static func hasSwiftIndex(in root: URL) -> Bool {
        let files = FileManager.default
        for scratch in [".build", ".build/index-build"] {
            let folder = root.appending(path: scratch, directoryHint: .isDirectory)
            let children = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            // `debug` is a link to `<triple>/debug`; the triple's folder holds the configurations.
            for child in children {
                for store in ["index/store", "debug/index/store"] where isFolder(child.appending(path: store)) {
                    return true
                }
            }
        }
        guard let data = try? Data(contentsOf: root.appending(path: "buildServer.json")),
            let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let buildRoot = config["build_root"] as? String
        else { return false }
        return isFolder(URL(filePath: buildRoot).appending(path: "Index.noindex/DataStore"))
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
