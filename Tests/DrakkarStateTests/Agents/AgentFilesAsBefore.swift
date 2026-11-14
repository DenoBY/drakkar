import DrakkarHostDarwin
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

extension DiskWorkspaces {
    /// Gives the agent copy at `copy` what an earlier Drakkar did.
    ///
    /// That is its own copy of `base`'s agent files with a snapshot, in place of the links
    /// `worktree-create` makes now. Such copies stay on disk and keep being synced.
    func copyAgentFilesAsBefore(into copy: URL, from base: URL) async throws {
        for root in ClaudeAgent.files.roots {
            let path = copy.appending(path: root, directoryHint: .notDirectory).path(percentEncoded: false)
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil {
                try FileManager.default.removeItem(atPath: path)
            }
        }
        let files = ClaudeAgent.files
        await AgentFileCopies.provide(
            from: base,
            into: copy,
            roots: files.roots,
            files: files,
            platform: DarwinPlatform(processes: runner)
        )
        let sync = AgentFilesSync(git: CLIGitClient(runner: runner))
        #expect(await sync.record(of: copy) != nil)
    }
}
