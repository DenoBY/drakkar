import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The indexes the host's language servers keep below its cache folder (``LanguageServerIndex``): the host notes
/// the root of each as its server starts, and removes those of a folder once the folder is gone for good, after
/// stopping the servers still running there.
package struct LanguageServerIndexes: Sendable {
    /// The longest root file read: it holds one path.
    static let rootFileLimit = 64 * 1024

    let cacheFolder: String
    /// The host's running servers; `nil` where none run.
    let servers: LanguageServerRuns?
    /// How long a server in a removed folder has to end by itself once its stdin is closed.
    let stopGrace: Duration
    let log: DrakkarLog

    /// Notes beside the index of a server of `language` rooted in `root` which root it indexes.
    ///
    /// A language that cannot name a folder notes nothing; a failure only goes to the log.
    func noteStart(language: String?, root: String) {
        guard let language, LanguageServerIndex.isFolderName(language) else { return }
        let folder = LanguageServerIndex.languageFolder(language, cacheFolder: cacheFolder)
        let file = folder + "/" + LanguageServerIndex.folderName(root: root) + LanguageServerIndex.rootFileSuffix
        guard Self.root(notedIn: file) != root else { return }
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try AtomicFile.write(Data(root.utf8), to: URL(filePath: file))
        } catch {
            log.error("Noting a language server's index failed", error: error)
        }
    }

    /// Removes the indexes of the servers rooted in `folder` or below it, now that the folder is gone for good.
    ///
    /// The host's servers still running there are stopped first, as a running server would write its index again.
    /// An index whose root is noted goes when that root is inside `folder`; one from before roots were noted goes
    /// only when it is `folder`'s own. Only real folders of the cache are walked, never links out of it.
    @concurrent
    func removeIndexes(inside folder: String) async {
        let folders = Self.spellings(of: folder)
        guard !folders.isEmpty else { return }
        await servers?.stop(inside: folder, grace: stopGrace)
        let indexes = cacheFolder + "/" + LanguageServerIndex.folder
        guard Self.isRealFolder(indexes) else { return }
        let suffix = LanguageServerIndex.rootFileSuffix
        for language in Self.names(in: indexes) {
            let languageFolder = indexes + "/" + language
            guard Self.isRealFolder(languageFolder) else { continue }
            let names = Set(Self.names(in: languageFolder))
            var gone: Set<String> = []
            for name in names where name.hasSuffix(suffix) && name.count > suffix.count {
                guard let root = Self.root(notedIn: languageFolder + "/" + name), Self.isPath(root, inside: folders)
                else { continue }
                gone.insert(String(name.dropLast(suffix.count)))
            }
            for spelling in folders {
                let index = LanguageServerIndex.folderName(root: spelling)
                if !names.contains(index + suffix) { gone.insert(index) }
            }
            for index in gone {
                remove(languageFolder + "/" + index, if: names.contains(index))
                remove(languageFolder + "/" + index + suffix, if: names.contains(index + suffix))
            }
        }
    }

    private func remove(_ path: String, if present: Bool) {
        guard present else { return }
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        do {
            // A link goes itself, never what it points to.
            try FileManager.default.removeItem(atPath: path)
        } catch {
            log.error("Removing a language server's index failed", error: error)
        }
    }

    /// `folder` as given and with its links resolved, without a trailing `/`; none for a path that is not absolute,
    /// or for `/`, inside which every index would be.
    static func spellings(of folder: String) -> Set<String> {
        let given = trimmed(folder)
        guard given.hasPrefix("/"), given != "/" else { return [] }
        let resolved = resolvedPath(of: given)
        return resolved.hasPrefix("/") && resolved != "/" ? [given, resolved] : [given]
    }

    /// Whether `path`, as given or with its links resolved, is one of `folders` or inside one.
    static func isPath(_ path: String, inside folders: Set<String>) -> Bool {
        let paths = [trimmed(path), resolvedPath(of: path)]
        return paths.contains { path in folders.contains { path == $0 || path.hasPrefix($0 + "/") } }
    }

    /// `path` with the links of the part that exists resolved, without a trailing `/`.
    static func resolvedPath(of path: String) -> String {
        trimmed(WorktreePaths.canonical(URL(filePath: path, directoryHint: .isDirectory)).path(percentEncoded: false))
    }

    private static func trimmed(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The root noted in a root file, `nil` when there is none or the file is not one.
    private static func root(notedIn file: String) -> String? {
        var info = stat()
        guard lstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, Int(info.st_size) <= rootFileLimit,
            let data = FileManager.default.contents(atPath: file)
        else { return nil }
        let root = data.lossyUTF8
        return root.hasPrefix("/") ? root : nil
    }

    private static func isRealFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func names(in folder: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    }
}
