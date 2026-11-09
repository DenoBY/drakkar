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

/// Tells whether ports are in use right now.
package protocol PortProbe: Sendable {
    /// True when every port of `block` can be bound on 127.0.0.1 now.
    func isFree(_ block: PortBlock) -> Bool
}

/// `PortProbe` that binds a TCP socket to each port on 127.0.0.1 and closes it again.
package struct SocketPortProbe: PortProbe {
    package init() {}

    package func isFree(_ block: PortBlock) -> Bool {
        block.ports.allSatisfy(Self.canBind)
    }

    /// Binds without `SO_REUSEADDR`: with it, BSD lets 127.0.0.1 share a port a server holds on 0.0.0.0.
    private static func canBind(_ port: Int) -> Bool {
        guard let port = UInt16(exactly: port) else { return false }
        #if canImport(Glibc)
            let descriptor = socket(AF_INET, Int32(SOCK_STREAM.rawValue), Int32(IPPROTO_TCP))
        #else
            let descriptor = socket(AF_INET, SOCK_STREAM, Int32(IPPROTO_TCP))
        #endif
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var address = sockaddr_in()
        #if canImport(Darwin)
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(descriptor, generic, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }
}

/// Hands out blocks of ports, never one a workspace's marker holds.
///
/// The markers are the only record: a deleted workspace's block is free again once its worktree is
/// purged. The ledger remembers every repository the host laid out this run, so a project whose
/// workspaces lie outside the workspace root still sees the blocks of the others; creations at once
/// are kept apart by the add gate, which writes each marker before the next block is chosen.
package actor PortLedger {
    private let probe: any PortProbe
    private let allocator: PortBlockAllocator
    private var repositories: Set<URL> = []

    /// Creates a ledger.
    ///
    /// - Parameters:
    ///   - probe: Tells which ports are in use.
    ///   - allocator: The range and size of the blocks.
    package init(probe: any PortProbe = SocketPortProbe(), allocator: PortBlockAllocator = .standard) {
        self.probe = probe
        self.allocator = allocator
    }

    /// Adds repositories whose markers hold blocks, by their common dirs.
    ///
    /// - Returns: Every repository remembered so far, these included.
    @discardableResult
    func remember(_ commonDirs: Set<URL>) -> Set<URL> {
        repositories.formUnion(commonDirs.map(\.standardizedFileURL))
        return repositories
    }

    /// Returns the first run of `count` blocks in a row that overlaps none of `taken` and whose ports are all
    /// free, as one block.
    ///
    /// - Throws: `PortAllocationError.exhausted` when no such run is left.
    func allocate(_ count: Int = 1, taken: [PortBlock]) throws(PortAllocationError) -> PortBlock {
        try allocator.allocate(count, taken: taken, isFree: probe.isFree)
    }

    /// The ports of one block, such as one project's of a workspace of several repositories.
    nonisolated var blockSize: Int {
        allocator.blockSize
    }
}

/// Reads the blocks of ports that Drakkar's markers on the host's disk hold.
enum PortMarkers {
    /// Returns the blocks in the markers of every worktree of the repositories with these common dirs: each
    /// one's own and the whole block of a workspace of several repositories, whose tens of projects not in
    /// it yet are held too.
    static func blocks(commonDirs: Set<URL>, log: any HostLog) -> [PortBlock] {
        commonDirs.flatMap { commonDir in
            gitdirs(commonDir: commonDir).flatMap { gitdir -> [PortBlock] in
                guard let marker = WorktreeMarkers.read(gitdir: gitdir, log: log) else { return [] }
                return [marker.ports, marker.groupPorts].compactMap(\.self)
            }
        }
    }

    /// Returns the common dirs of the repositories with worktrees under the workspace root:
    /// `<root>/<repo key>/<name>`, `<root>/<root key>/<name>/<project>` and those in its trash.
    static func commonDirs(under root: URL) -> Set<URL> {
        // A trashed workspace keeps its block until the purge, whose teardown gets that `PORT`.
        let trash = root.appending(path: TrashedWorktree.rootTrashFolder, directoryHint: .isDirectory)
        var found = Set(
            trashRecords(in: trash).map {
                URL(filePath: $0.commonDir, directoryHint: .isDirectory).standardizedFileURL
            }
        )
        for key in subfolders(of: root) {
            // The folder of a workspace of a folder of several repositories without git holds its projects.
            let worktrees = subfolders(of: key).flatMap { folder in
                gitdir(of: folder) == nil ? subfolders(of: folder) : [folder]
            }
            for worktree in worktrees {
                if let gitdir = gitdir(of: worktree) {
                    // `<common dir>/worktrees/<id>/`
                    found.insert(gitdir.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL)
                }
            }
        }
        return found
    }

    /// The gitdirs of the linked worktrees of a repository whose `gitdir` file names their checkout, read from the
    /// common dir: a worktree whose folder is gone still has its marker there.
    static func gitdirs(commonDir: URL) -> [URL] {
        let folder = commonDir.appending(path: "worktrees", directoryHint: .isDirectory)
        // The folder appears with the first linked worktree.
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return ids.sorted().compactMap { id in
            let gitdir = folder.appending(path: id, directoryHint: .isDirectory)
            let file = gitdir.appending(path: "gitdir")
            guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)),
                !data.lossyUTF8.trimming(.whitespacesAndNewlines).isEmpty
            else { return nil }
            return gitdir
        }
    }

    /// The records of a trash folder, each one that describes an entry beside it, as the trash reads them.
    static func trashRecords(in folder: URL) -> [TrashedWorktree] {
        // The folder appears with the first Delete.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            let file = folder.appending(path: name)
            guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)),
                let record = TrashedWorktree.decode(data),
                (1...TrashedWorktree.currentVersion).contains(record.version),
                isOneName(record.entry), isOneName(record.name),
                DiskFiles.realPath(record.recordFile.path(percentEncoded: false))
                    == DiskFiles.realPath(file.path(percentEncoded: false))
            else { return nil }
            return record
        }
    }

    private static func isOneName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    private static func subfolders(of folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().compactMap { name in
            let entry = folder.appending(path: name, directoryHint: .isDirectory)
            var info = stat()
            guard lstat(entry.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                return nil
            }
            return entry
        }
    }

    /// The gitdir a worktree's `.git` file points to; `nil` for a folder that is not a linked worktree.
    private static func gitdir(of worktree: URL) -> URL? {
        let dotGit = worktree.appending(path: ".git")
        guard let data = FileManager.default.contents(atPath: dotGit.path(percentEncoded: false)) else {
            return nil
        }
        let text = data.lossyUTF8.trimming(.whitespacesAndNewlines)
        let prefix = "gitdir:"
        guard text.hasPrefix(prefix) else { return nil }
        let path = text.dropFirst(prefix.count).trimming(.whitespaces)
        guard !path.isEmpty else { return nil }
        return path.hasPrefix("/")
            ? URL(filePath: path, directoryHint: .isDirectory)
            : worktree.appending(path: path, directoryHint: .isDirectory)
    }
}
