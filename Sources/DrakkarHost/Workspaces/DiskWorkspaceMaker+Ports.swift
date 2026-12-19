import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension DiskWorkspaceMaker {
    package func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock] {
        // In the gate: a creation alongside then counts the blocks written here, and the reverse.
        let given = await addGate.run {
            var given: [URL: PortBlock] = [:]
            for worktree in worktrees {
                let file: URL
                do {
                    file = try await git.gitPath(DrakkarWorktreeMarker.fileName, in: worktree)
                } catch {
                    platform.log.error("Locating a marker for ports failed", detail: String(describing: error))
                    continue
                }
                // A workspace without a marker has nowhere to keep a block; one with a block keeps it.
                guard let marker = WorktreeMarkers.read(at: file, log: platform.log), marker.ports == nil else {
                    continue
                }
                guard let block = await allocatePorts(for: [project], layout: layout) else { break }
                do {
                    // Only the block is written: the rest may have changed since the read.
                    let written = try await markers.update(at: file) { $0.ports = block }
                    if written?.ports == block { given[worktree] = block }
                } catch {
                    platform.log.error("Writing the ports into a marker failed", detail: String(describing: error))
                }
            }
            return given
        }
        if !given.isEmpty { await worktreesChanged(project) }
        return given
    }

    /// Returns a run of `count` blocks of ports in a row, as one block, that no workspace holds and none of
    /// whose ports is in use.
    ///
    /// Taken blocks come from the markers of every worktree of `projects`, of the repositories with
    /// workspaces under the workspace root and of every repository the ledger remembers from this run.
    /// Call it inside the add gate.
    ///
    /// - Returns: The block, `nil` when none is left: the workspace is then made without ports.
    func allocatePorts(for projects: [URL], layout: WorktreeLayout, count: Int = 1) async -> PortBlock? {
        var commonDirs = Set<URL>()
        for project in projects {
            do {
                commonDirs.insert(try await git.commonDir(in: project).standardizedFileURL)
            } catch {
                platform.log.error("Finding the common dir for ports failed", detail: String(describing: error))
            }
        }
        if let root = layout.root {
            commonDirs.formUnion(PortMarkers.commonDirs(under: root))
        }
        let known = await ports.remember(commonDirs)
        do {
            return try await ports.allocate(count, taken: PortMarkers.blocks(commonDirs: known, log: platform.log))
        } catch {
            platform.log.error("No free block of ports is left")
            return nil
        }
    }
}
