import Darwin
import DrakkarCore
import Foundation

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
        let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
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
/// purged. The ledger remembers every repository Drakkar worked in this run, so a project whose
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
    package func remember(_ commonDirs: Set<URL>) -> Set<URL> {
        repositories.formUnion(commonDirs.map(\.standardizedFileURL))
        return repositories
    }

    /// Returns the first block that overlaps none of `taken` and whose ports are all free.
    ///
    /// - Parameter taken: Blocks the workspaces' markers hold.
    /// - Returns: The block.
    /// - Throws: `PortAllocationError.exhausted` when no block is left.
    package func allocate(taken: [PortBlock]) throws(PortAllocationError) -> PortBlock {
        try allocator.allocate(taken: taken, isFree: probe.isFree)
    }
}

/// Reads the blocks of ports that Drakkar's markers hold.
enum PortMarkers {
    /// Returns the blocks in the markers of every worktree of the repositories with these common dirs.
    static func blocks(commonDirs: Set<URL>) -> [PortBlock] {
        commonDirs.flatMap { commonDir in
            GitWorktreeInventory.gitdirs(commonDir: commonDir).values.compactMap {
                WorktreeMarkerStore.read(gitdir: $0)?.ports
            }
        }
    }

    /// Returns the common dirs of the repositories with worktrees under the workspace root:
    /// `<root>/<repo key>/<name>`, `<root>/links/<ws-N>/<repository>` and those in its trash.
    static func commonDirs(under root: URL) -> Set<URL> {
        // A trashed workspace keeps its block until the purge, whose teardown gets that `PORT`.
        let trash = root.appending(path: TrashedWorktree.rootTrashFolder, directoryHint: .isDirectory)
        var found = Set(
            WorktreeTrash.records(in: trash).map {
                URL(filePath: $0.commonDir, directoryHint: .isDirectory).standardizedFileURL
            }
        )
        for group in subfolders(of: root) {
            // A linked workspace is one level deeper: its members sit in `links/<ws-N>/`.
            let worktrees =
                group.lastPathComponent == WorktreeLocation.linksFolder
                ? subfolders(of: group).flatMap(subfolders(of:)) : subfolders(of: group)
            for worktree in worktrees {
                if let gitdir = gitdir(of: worktree) {
                    // `<common dir>/worktrees/<id>/`
                    found.insert(gitdir.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL)
                }
            }
        }
        return found
    }

    private static func subfolders(of folder: URL) -> [URL] {
        let entries = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return (entries ?? []).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    /// The gitdir a worktree's `.git` file points to; `nil` for a folder that is not a linked worktree.
    private static func gitdir(of worktree: URL) -> URL? {
        let dotGit = worktree.appending(path: ".git")
        guard let data = FileManager.default.contents(atPath: dotGit.path(percentEncoded: false)) else {
            return nil
        }
        let text = data.lossyUTF8.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "gitdir:"
        guard text.hasPrefix(prefix) else { return nil }
        let path = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return nil }
        return path.hasPrefix("/")
            ? URL(filePath: path, directoryHint: .isDirectory)
            : worktree.appending(path: path, directoryHint: .isDirectory)
    }
}
