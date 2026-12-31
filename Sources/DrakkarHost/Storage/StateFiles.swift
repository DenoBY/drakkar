import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Small files of the engine's state in its data folder, 0600, each `{"version": N, …}` through ``VersionedFile``, or
/// nothing kept without a folder.
///
/// A file from a newer Drakkar is neither read nor written over; one that cannot be read is set aside, and when it cannot
/// be set aside it is not written over either.
struct StateFiles {
    private let folder: URL?
    private let log: DrakkarLog
    /// A file this run must not write over: unreadable and not set aside, or from a newer Drakkar.
    private var keptAsIs: Set<String> = []

    /// Keeps files in `folder`; `nil` keeps nothing.
    init(folder: URL?, log: DrakkarLog) {
        self.folder = folder
        self.log = log
    }

    /// The contents of the file `name`, `nil` when there is none or it cannot be read.
    mutating func read<Content: StateFileContent>(_ type: Content.Type, from name: String) -> Content? {
        guard let file = file(Content.self, named: name) else { return nil }
        let found = file.read()
        switch found {
        case .missing:
            return nil
        case .content(let content, _):
            return content
        case .unreadable(let reason):
            log.error("\(name) not read", detail: reason)
        case .newer(let version):
            // Reading a newer layout could drop what this version does not know, and the next write would erase it.
            log.error("\(name) comes from a newer Drakkar (version \(version)); left as it is")
        case .older(let version):
            log.error("\(name) is of version \(version), older than this Drakkar reads; left as it is")
        case .broken:
            log.error("\(name) is broken; set aside")
            if file.setAside() == nil { keptAsIs.insert(name) }
            return nil
        }
        if found.keepsFile { keptAsIs.insert(name) }
        return nil
    }

    /// Writes `content` to the file `name`, in place of what it held.
    func write<Content: StateFileContent>(_ content: Content, to name: String) {
        guard let file = file(Content.self, named: name), !keptAsIs.contains(name) else { return }
        do throws(VersionedFileError) {
            try file.write(content)
        } catch {
            log.error("\(name) not written", error: error)
        }
    }

    func file<Content: StateFileContent>(_ type: Content.Type, named name: String) -> VersionedFile<Content>? {
        guard let folder else { return nil }
        return VersionedFile(
            url: folder.appending(path: name, directoryHint: .notDirectory),
            versions: Content.Versions.self,
            mode: 0o600,
            coding: Content.coding
        )
    }
}

/// What one of ``StateFiles`` holds.
protocol StateFileContent: Codable, Sendable {
    associatedtype Versions: DataFileVersions
    static var coding: VersionedFileCoding { get }
}

extension StateFileContent {
    static var coding: VersionedFileCoding { .readable }
}
