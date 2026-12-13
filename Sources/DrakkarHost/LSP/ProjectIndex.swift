#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Whether a language server has what it needs to find references across its project, on the host's disk.
///
/// sourcekit-lsp finds references only in the index a build writes, and without one answers none
/// for every declaration; the other servers read the project's sources themselves.
enum ProjectIndex {
    /// Whether the server of `language` for the project at `root` can tell which members its project uses.
    static func isReady(language: String, root: String) -> Bool {
        guard language == "swift" else { return true }
        return hasSwiftIndex(in: root)
    }

    /// Whether a build left an index store sourcekit-lsp reads for the project at `root`.
    ///
    /// SwiftPM writes it to `.build/<configuration>/index/store`, and sourcekit-lsp's own background
    /// indexing to the same place under `.build/index-build`. An Xcode project reaches sourcekit-lsp
    /// only through xcode-build-server, whose `buildServer.json` names the DerivedData folder; the
    /// DerivedData of a project found any other way is not trusted to be the one the server reads.
    static func hasSwiftIndex(in root: String) -> Bool {
        for scratch in [".build", ".build/index-build"] {
            let folder = root + "/" + scratch
            let children = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            // `debug` is a link to `<triple>/debug`; the triple's folder holds the configurations.
            for child in children {
                for store in ["index/store", "debug/index/store"]
                where LanguageServerSetup.isFolder(folder + "/" + child + "/" + store) {
                    return true
                }
            }
        }
        guard let data = try? Data(contentsOf: URL(filePath: root + "/buildServer.json")),
            let buildRoot = (try? JSONDecoder().decode(BuildServer.self, from: data))?.buildRoot
        else { return false }
        return LanguageServerSetup.isFolder(buildRoot + "/Index.noindex/DataStore")
    }

    /// What `buildServer.json` of xcode-build-server tells.
    private struct BuildServer: Decodable {
        var buildRoot: String?

        private enum CodingKeys: String, CodingKey {
            case buildRoot = "build_root"
        }
    }
}
