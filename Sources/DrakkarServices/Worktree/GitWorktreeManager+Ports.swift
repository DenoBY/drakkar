import DrakkarCore
import Foundation
import os

extension GitWorktreeManager {
    private static let portsLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    package func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock] {
        // In the gate: a creation alongside then counts the blocks written here, and the reverse.
        await addGate.run {
            var given: [URL: PortBlock] = [:]
            for worktree in worktrees {
                let marker: DrakkarWorktreeMarker?
                do {
                    marker = try await markers.read(in: worktree)
                } catch {
                    Self.logPortsFailure("Reading a marker for ports", error)
                    continue
                }
                // A workspace without a marker has nowhere to keep a block; one with a block keeps it.
                guard var marker, marker.ports == nil else { continue }
                guard let block = await allocatePorts(for: [project], layout: layout) else { break }
                marker.ports = block
                do {
                    try await markers.write(marker, in: worktree)
                    given[worktree] = block
                } catch {
                    Self.logPortsFailure("Writing the ports into a marker", error)
                }
            }
            return given
        }
    }

    /// Returns a block of ports no workspace holds and none of whose ports is in use.
    ///
    /// Taken blocks come from the markers of every worktree of `projects` and of the repositories with
    /// workspaces under the workspace root. Call it inside the add gate.
    ///
    /// - Returns: The block, `nil` when none is left: the workspace is then made without ports.
    func allocatePorts(for projects: [URL], layout: WorktreeLayout) async -> PortBlock? {
        var commonDirs = Set<URL>()
        for project in projects {
            do {
                commonDirs.insert(try await git.commonDir(in: project).standardizedFileURL)
            } catch {
                Self.logPortsFailure("Finding the common dir for ports", error)
            }
        }
        if let root = layout.root {
            commonDirs.formUnion(PortMarkers.commonDirs(under: root))
        }
        do {
            return try await ports.allocate(taken: PortMarkers.blocks(commonDirs: commonDirs))
        } catch {
            Self.portsLog.error("No free block of ports is left")
            return nil
        }
    }

    private static func logPortsFailure(_ step: String, _ error: any Error) {
        portsLog.error("\(step, privacy: .public) failed: \(String(describing: error), privacy: .private)")
    }

    /// Returns the block of ports in a worktree's marker, `nil` when it has none or cannot be read.
    func portsOf(_ worktree: URL) async -> PortBlock? {
        do {
            return try await markers.read(in: worktree)?.ports
        } catch {
            Self.logPortsFailure("Reading a marker for ports", error)
            return nil
        }
    }
}
