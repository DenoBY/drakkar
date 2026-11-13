import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Small files of the engine's state in its data folder, 0600, each `{"version": N, …}`, or nothing kept without a
/// folder.
///
/// A file from a newer Drakkar is neither read nor written over; one that cannot be read is set aside, and when it cannot
/// be set aside it is not written over either.
struct StateFiles {
    /// Version of the files' layout.
    let version: Int
    private let folder: URL?
    private let log: any HostLog
    /// A file this run must not write over: unreadable and not set aside, or from a newer Drakkar.
    private var keptAsIs: Set<String> = []

    /// Keeps files of `version` in `folder`; `nil` keeps nothing.
    init(folder: URL?, version: Int, log: any HostLog) {
        self.folder = folder
        self.version = version
        self.log = log
    }

    /// The contents of the file `name`, `nil` when there is none or it cannot be read.
    mutating func read<Content: Decodable>(_ type: Content.Type, from name: String) -> Content? {
        guard let file = folder?.appending(path: name, directoryHint: .notDirectory) else { return nil }
        let data: Data
        do {
            guard let read = try StoredFile.read(file) else { return nil }
            data = read
        } catch {
            log.error("\(name) not read", detail: error.reason)
            keptAsIs.insert(name)
            return nil
        }
        // Reading a newer layout could drop what this version does not know, and the next write would erase it.
        if let found = StoredFile.version(of: data), found > version {
            log.error("\(name) comes from a newer Drakkar (version \(found)); left as it is")
            keptAsIs.insert(name)
            return nil
        }
        guard let content = try? JSONDecoder().decode(Content.self, from: data) else {
            log.error("\(name) is broken; set aside")
            if !StoredFile.setAside(file) { keptAsIs.insert(name) }
            return nil
        }
        return content
    }

    /// Writes `content` to the file `name`, in place of what it held.
    func write(_ content: some Encodable, to name: String) {
        guard let file = folder?.appending(path: name, directoryHint: .notDirectory), !keptAsIs.contains(name) else {
            return
        }
        do throws(StoredFile.Failure) {
            guard let data = try? StoredFile.encode(content) else { return log.error("\(name) not written: no JSON") }
            try StoredFile.write(data, to: file)
        } catch {
            log.error("\(name) not written", detail: error.reason)
        }
    }
}
