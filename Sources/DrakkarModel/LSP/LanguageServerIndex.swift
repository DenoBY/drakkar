/// Where a machine's language servers keep their index of a project: `<cache>/index/<language>/<name>-<digest>`,
/// the `${CACHE}` of a server, with `<name>-<digest>.root` beside it naming the root it indexes.
///
/// The host writes the root beside the folder, not in it: the folder is the server's own. It removes both once the
/// root's folder is gone for good.
package enum LanguageServerIndex {
    /// The folder below a machine's cache folder that holds a folder per language.
    package static let folder = "index"
    /// The ending of the file beside an index folder that names its root.
    package static let rootFileSuffix = ".root"

    /// The folder of a language's indexes below `cacheFolder`.
    package static func languageFolder(_ language: String, cacheFolder: String) -> String {
        "\(cacheFolder)/\(folder)/\(language)"
    }

    /// The name of the index folder of a root: the root's folder name for readability, then a hash of the whole
    /// path, so two projects of one name do not share an index.
    package static func folderName(root: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in root.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        let name = PathText.lastPart(of: root)
        let digest = String(hash, radix: 16).prefix(8)
        return "\(name.isEmpty ? "repo" : name)-\(digest)"
    }

    /// The `${CACHE}` of a server of `language` rooted in `root`.
    package static func directory(language: String, root: String, cacheFolder: String) -> String {
        languageFolder(language, cacheFolder: cacheFolder) + "/" + folderName(root: root)
    }

    /// Whether `language` can name a folder of indexes: one plain path component.
    ///
    /// A language comes from the user's `lsp.json`, and a host builds paths of it.
    package static func isFolderName(_ language: String) -> Bool {
        !language.isEmpty && language != "." && language != ".." && language.utf8.count <= 255
            && !language.unicodeScalars.contains { $0 == "/" || $0 == "\0" }
    }
}

extension LanguageServerSearch {
    /// The `${CACHE}` directory for a server and root on the machine (``LanguageServerIndex``).
    package func indexDirectory(language: String, root: String) -> String {
        LanguageServerIndex.directory(language: language, root: root, cacheFolder: cacheFolder)
    }
}
